# frozen_string_literal: true

require 'rails_helper'

# ブロック・ミュートした相手からの通知を、APIでの操作と受信の両方で止める
RSpec.describe 'Notifications from blocked and muted accounts' do # rubocop:disable RSpec/DescribeClass
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:remote) { create(:actor, :remote) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback', confidential: false)
  end
  let(:token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: owner.id, application: application, scopes: 'read write follow',
                                    expires_in: 2.hours)
  end
  let(:auth) { { 'Authorization' => "Bearer #{token.token}" } }

  it 'removes the notifications from an account when it is blocked' do
    create(:notification, account: owner, from_account: remote)
    other = create(:notification, account: owner)

    post "/api/v1/accounts/#{remote.id}/block", headers: auth

    expect(response).to have_http_status(:ok)
    expect(Notification.where(from_account: remote)).to be_empty
    expect(Notification.exists?(other.id)).to be(true)
  end

  it 'reads notifications=false sent as a form value' do
    post "/api/v1/accounts/#{remote.id}/mute", params: { notifications: 'false' }, headers: auth

    expect(owner.mutes.find_by(target_actor: remote).notifications).to be(false)
  end

  it 'mutes the notifications too when the parameter is omitted' do
    post "/api/v1/accounts/#{remote.id}/mute", headers: auth

    expect(owner.mutes.find_by(target_actor: remote).notifications).to be(true)
  end

  it 'reads "0" as false and an empty value as true' do
    post "/api/v1/accounts/#{remote.id}/mute", params: { notifications: '0' }, headers: auth
    expect(owner.mutes.find_by(target_actor: remote).notifications).to be(false)

    post "/api/v1/accounts/#{remote.id}/mute", params: { notifications: '' }, headers: auth
    expect(owner.mutes.find_by(target_actor: remote).notifications).to be(true)
  end

  it 'removes the notifications from a domain when it is blocked' do
    create(:notification, account: owner, from_account: remote)
    other = create(:notification, account: owner)

    post '/api/v1/domain_blocks', params: { domain: remote.domain.upcase }, headers: auth

    expect(Notification.where(from_account: remote)).to be_empty
    expect(Notification.exists?(other.id)).to be(true)
  end

  describe 'a mention from a blocked account delivered to the shared inbox' do
    let(:verifier) { instance_double(HttpSignatureVerifier, verify!: true) }
    let(:headers) do
      { 'Content-Type' => 'application/activity+json',
        'Signature' => %(keyId="#{remote.ap_id}#main-key",algorithm="rsa-sha256",headers="(request-target) host date",signature="x") }
    end
    let(:activity) do
      note = { 'id' => "#{remote.ap_id}/statuses/1", 'type' => 'Note', 'attributedTo' => remote.ap_id,
               'content' => '<p>hello</p>', 'to' => [owner.ap_id], 'cc' => [], 'published' => Time.current.iso8601,
               'tag' => [{ 'type' => 'Mention', 'href' => owner.ap_id, 'name' => '@owner' }] }
      { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => "#{remote.ap_id}/activities/1",
        'type' => 'Create', 'actor' => remote.ap_id, 'object' => note }.to_json
    end

    before { allow(HttpSignatureVerifier).to receive(:new).and_return(verifier) }

    it 'accepts the post but does not notify' do
      create(:block, actor: owner, target_actor: remote)

      perform_enqueued_jobs { post '/inbox', params: activity, headers: headers }

      expect(response).to have_http_status(:accepted)
      expect(Notification.where(account: owner)).to be_empty
    end

    it 'notifies about the same mention from an account that is not blocked' do
      perform_enqueued_jobs { post '/inbox', params: activity, headers: headers }

      expect(Notification.where(account: owner, notification_type: 'mention')).to exist
    end
  end
end
