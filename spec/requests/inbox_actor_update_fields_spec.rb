# frozen_string_literal: true

require 'rails_helper'
require 'vips'

# 受け取ったプロフィールの更新(Update)は、表示名や自己紹介だけでなく、鍵・inbox・承認制・
# プロフィール欄など、アカウントの文書のすべての項目に反映する(MastodonのProcessAccountServiceと同じ)
RSpec.describe 'Profile updates received in the inbox', type: :request do
  include ActiveJob::TestHelper

  let(:uri) { 'https://bots.example/users/kit' }
  let(:account) do
    create(:actor, :remote, ap_id: uri, username: 'kit', domain: 'bots.example', actor_type: 'Service',
                            inbox_url: "#{uri}/inbox", manually_approves_followers: false,
                            fields: [{ name: 'Home', value: 'bots.example' }].to_json)
  end
  let(:new_pem) { OpenSSL::PKey::RSA.new(2048).public_key.to_pem }
  let(:document) do
    { 'id' => uri, 'type' => 'Service', 'preferredUsername' => 'kit', 'name' => 'Kit',
      'inbox' => 'https://bots.example/inboxes/kit', 'outbox' => "#{uri}/outbox",
      'endpoints' => { 'sharedInbox' => 'https://bots.example/shared' }, 'manuallyApprovesFollowers' => true,
      'publicKey' => { 'id' => "#{uri}#main-key", 'owner' => uri, 'publicKeyPem' => new_pem } }
  end
  let(:headers) do
    { 'Content-Type' => 'application/activity+json',
      'Signature' => %(keyId="#{uri}#main-key",algorithm="rsa-sha256",headers="(request-target) host date",signature="x") }
  end

  before do
    allow(HttpSignatureVerifier).to receive(:new).and_return(instance_double(HttpSignatureVerifier, verify!: true))
  end

  def deliver(object)
    activity = { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => "#{uri}#updates/#{SecureRandom.hex(4)}",
                 'type' => 'Update', 'actor' => account.ap_id, 'object' => object }
    post '/inbox', params: activity.to_json, headers: headers
  end

  it 'replaces the key, the inbox, the shared inbox and whether follows need approval' do
    deliver(document)

    expect(response).to have_http_status(:accepted)
    expect(account.reload).to have_attributes(
      inbox_url: 'https://bots.example/inboxes/kit', shared_inbox_url: 'https://bots.example/shared',
      public_key: new_pem, manually_approves_followers: true
    )
  end

  it 'removes the profile fields when the account removed all of them' do
    deliver(document)

    expect(JSON.parse(account.reload.fields)).to eq([])
  end

  it 'turns approval of follows off when the document no longer asks for it' do
    account.update!(manually_approves_followers: true)

    deliver(document.except('manuallyApprovesFollowers'))

    expect(account.reload.manually_approves_followers).to be(false)
  end

  it 'ignores an update whose object is another account or has no id' do
    other = create(:actor, :remote, domain: 'bots.example', ap_id: 'https://bots.example/users/other', display_name: 'Other')

    deliver(document.merge('id' => other.ap_id, 'name' => 'Taken over'))
    deliver(document.except('id').merge('name' => 'Taken over'))

    expect(response).to have_http_status(:accepted)
    expect(other.reload.display_name).to eq('Other')
    expect(account.reload.display_name).not_to eq('Taken over')
  end

  it 'accepts but does not apply an update that cannot be saved (no inbox)' do
    deliver(document.except('inbox').merge('name' => 'No inbox'))

    expect(response).to have_http_status(:accepted)
    expect(account.reload.display_name).not_to eq('No inbox')
  end

  it 'accepts an update whose object is only a URI' do
    deliver(uri)

    expect(response).to have_http_status(:accepted)
  end

  it 'removes the avatar it had taken in when the account removed its avatar' do
    account.update!(raw_data: document.merge('icon' => { 'type' => 'Image', 'url' => 'https://bots.example/a.png' }).to_json)
    ActorImageProcessor.new(account).attach_avatar_with_folder(
      io: StringIO.new(Vips::Image.black(20, 20).write_to_buffer('.png')), filename: 'a.png', content_type: 'image/png',
      source_url: 'https://bots.example/a.png'
    )
    allow(OutboundHttp).to receive(:get)

    perform_enqueued_jobs { deliver(document) }

    expect(account.reload.avatar).not_to be_attached
    expect(OutboundHttp).not_to have_received(:get)
  end
end
