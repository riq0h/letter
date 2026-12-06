# frozen_string_literal: true

require 'rails_helper'

# プッシュ購読で、クライアントが送ってこなかった通知の種類は送らない(Mastodonと同じ)
RSpec.describe 'Push subscription alerts that were not sent', type: :request do
  include ActiveJob::TestHelper

  let(:user) { create(:actor, note: '') }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Push Client', redirect_uri: 'https://localhost', confidential: false)
  end
  let(:access_token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application, scopes: 'read write follow push')
  end
  let(:auth) { { 'Authorization' => "Bearer #{access_token.token}" } }
  let(:client_key) { OpenSSL::PKey::EC.generate('prime256v1') }
  let(:subscription_keys) do
    { p256dh: Base64.urlsafe_encode64(client_key.public_key.to_bn.to_s(2), padding: false),
      auth: Base64.urlsafe_encode64(SecureRandom.random_bytes(16), padding: false) }
  end

  def subscribe(alerts)
    post '/api/v1/push/subscription',
         params: { subscription: { endpoint: 'https://push.example/send/device', keys: subscription_keys }, data: { alerts: alerts } },
         headers: auth
  end

  def subscription
    WebPushSubscription.find_by(access_token_id: access_token.id)
  end

  def pushes_for(type)
    clear_enqueued_jobs
    WebPushDelivery.deliver_to_actor(user, type, 'Title', 'Body')
    enqueued_jobs.count { |job| job['job_class'] == 'SendWebPushNotificationJob' }
  end

  it 'does not send the types the client left out' do
    subscribe(mention: true, favourite: 'true')

    expect(response).to have_http_status(:created)
    expect(response.parsed_body['alerts']).to eq('mention' => true, 'favourite' => true)
    expect(pushes_for('mention')).to eq(1)
    expect(%w[quote follow follow_request reblog poll].map { |type| pushes_for(type) }).to all(eq(0))
  end

  it 'turns off the types left out when the alerts are changed' do
    subscribe(mention: true, follow: true)

    put '/api/v1/push/subscription', params: { data: { alerts: { mention: true } } }, headers: auth

    expect(response.parsed_body['alerts']).to eq('mention' => true)
    expect(pushes_for('follow')).to eq(0)
  end

  it 'asks the push service to keep a notification for 96 hours' do
    subscribe(mention: true)
    vapid_pem = OpenSSL::PKey::EC.generate('prime256v1').to_pem
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with('VAPID_PUBLIC_KEY').and_return(Base64.encode64(vapid_pem))
    allow(ENV).to receive(:[]).with('VAPID_PRIVATE_KEY').and_return(Base64.encode64(vapid_pem))
    allow(WebPushDelivery).to receive(:ssrf_safe_url?).and_return(true)
    allow(OutboundHttp).to receive(:request)
      .and_return(OutboundHttp::Response.new(code: 201, message: '', headers: {}, body: ''))

    WebPushDelivery.deliver_to_subscription(subscription, 'mention', 'Title', 'Body')

    expect(OutboundHttp).to have_received(:request).with(:post, 'https://push.example/send/device',
                                                         hash_including(headers: hash_including('TTL' => 96.hours.to_i.to_s)))
  end
end
