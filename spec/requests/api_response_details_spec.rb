# frozen_string_literal: true

require 'rails_helper'

# APIの応答の細部をMastodonにそろえる: 返すものの無い操作の本文({})、検証の失敗の理由、
# アプリの登録の応答、プッシュ購読、/api/v1/instance のヘッダ
RSpec.describe 'API response details', type: :request do
  let(:user) { create(:actor, username: 'owner', local: true) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback', confidential: false)
  end
  let(:token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application,
                                    scopes: 'read write follow push', expires_in: 2.hours)
  end
  let(:auth) { { 'Authorization' => "Bearer #{token.token}" } }

  describe 'operations that return nothing' do
    def notification
      sender = create(:actor, :remote)
      create(:notification, account: user, from_account: sender, notification_type: 'follow',
                            activity_type: 'Follow', activity_id: create(:follow, actor: sender, target_actor: user).id.to_s)
    end

    it 'answers with an empty JSON object' do
      requests = {
        "/api/v1/notifications/#{notification.id}/dismiss" => :post,
        '/api/v1/notifications/clear' => :post,
        '/api/v2/notifications/clear' => :post,
        "/api/v2/notifications/ungrouped-#{notification.id}/dismiss" => :post,
        "/api/v1/scheduled_statuses/#{create(:scheduled_status, actor: user).id}" => :delete,
        "/api/v1/announcements/#{Announcement.create!(content: '<p>example</p>', published: true).id}/dismiss" => :post
      }

      aggregate_failures do
        requests.each do |path, verb|
          process verb, path, headers: auth

          expect(response).to have_http_status(:ok), path
          expect(response.media_type).to eq('application/json'), path
          expect(response.body).to eq('{}'), path
        end
      end
    end
  end

  describe 'validation errors' do
    it 'puts the reasons into error' do
      post '/api/v1/lists', params: { title: '' }, headers: auth

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body['error']).to eq("Validation failed: Title can't be blank")
      expect(response.parsed_body['details']).to eq(["Title can't be blank"])
    end
  end

  describe 'GET /api/v1/instance' do
    it 'marks the endpoint as deprecated without announcing that it goes away' do
      get '/api/v1/instance'

      expect(response).to have_http_status(:ok)
      expect(response.headers['Deprecation']).to eq("@#{Time.utc(2022, 11, 14).to_i}")
      expect(response.headers['Sunset']).to be_nil
    end
  end

  describe 'POST /api/v1/apps' do
    it 'accepts redirect_uris as an array and returns the registered application' do
      post '/api/v1/apps', params: { client_name: 'Client', scopes: 'read write',
                                     redirect_uris: ['https://app.example/callback', 'org.example.app://callback'] }.to_json,
                           headers: { 'Content-Type' => 'application/json' }

      expect(response).to have_http_status(:created)
      app = Doorkeeper::Application.last
      expect(app.redirect_uri).to eq("https://app.example/callback\norg.example.app://callback")
      expect(response.parsed_body).to include(
        'id' => app.id.to_s, 'name' => 'Client', 'website' => nil, 'scopes' => %w[read write],
        'redirect_uris' => ['https://app.example/callback', 'org.example.app://callback'],
        'client_id' => app.uid, 'client_secret' => app.secret, 'client_secret_expires_at' => 0
      )
    end

    it 'returns null for vapid_key when no key is configured' do
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with('VAPID_PUBLIC_KEY').and_return(nil)
      allow(Rails.application.credentials).to receive(:dig).and_call_original
      allow(Rails.application.credentials).to receive(:dig).with(:vapid, :public_key).and_return(nil)

      post '/api/v1/apps', params: { client_name: 'Client', redirect_uris: 'https://app.example/callback' }

      expect(response.parsed_body).to include('vapid_key' => nil)
    end
  end

  describe 'GET /api/v1/apps/verify_credentials' do
    it 'returns the id, scopes and redirect_uris of the application, but not the secret' do
      get '/api/v1/apps/verify_credentials', headers: auth

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include('id' => application.id.to_s, 'name' => 'Client',
                                              'scopes' => application.scopes.to_a,
                                              'redirect_uris' => ['https://app.example/callback'])
      expect(response.parsed_body).not_to have_key('client_secret')
    end
  end

  describe '/api/v1/push/subscription' do
    let(:p256dh) do
      Base64.urlsafe_encode64(OpenSSL::PKey::EC.generate('prime256v1').public_key.to_bn.to_s(2), padding: false)
    end
    let(:auth_secret) { Base64.urlsafe_encode64(SecureRandom.random_bytes(16), padding: false) }

    def subscribe(policy)
      post '/api/v1/push/subscription',
           params: { subscription: { endpoint: 'https://push.example/relay/device', keys: { p256dh: p256dh, auth: auth_secret } },
                     data: { alerts: { mention: true }, policy: policy } },
           headers: auth
    end

    it 'stores an unknown policy as all and says that it sends the legacy encryption' do
      subscribe('everyone-please')

      expect(response).to have_http_status(:created)
      expect(WebPushSubscription.last.data_hash['policy']).to eq('all')
      expect(response.parsed_body).to include('policy' => 'all', 'standard' => false)
    end

    it 'keeps a known policy and normalizes an unknown one on update' do
      subscribe('followed')
      expect(response.parsed_body['policy']).to eq('followed')

      put '/api/v1/push/subscription', params: { data: { policy: 'friends' } }, headers: auth

      expect(response.parsed_body['policy']).to eq('all')
    end

    it 'answers DELETE with an empty object even when nothing is subscribed' do
      delete '/api/v1/push/subscription', headers: auth

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq({})
    end

    it 'removes the subscription of the token' do
      subscribe('all')

      delete '/api/v1/push/subscription', headers: auth

      expect(response.parsed_body).to eq({})
      expect(WebPushSubscription.where(access_token_id: token.id)).to be_empty
    end
  end
end
