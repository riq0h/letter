# frozen_string_literal: true

require 'rails_helper'

# DMの会話(/api/v1/conversations)。最後のメッセージを消したら1つ前のメッセージを最後にし、メッセージが
# 残らなければ会話を一覧から消す(MastodonのAccountConversation.remove_status と同じ)。
# 宛先に同じアカウントが重ねて書かれたDMも、会話に入れる
RSpec.describe 'Direct message conversations', type: :request do
  let(:owner) { create(:actor, username: 'owner') }
  let!(:bob) do
    create(:actor, :remote, username: 'bob', domain: 'far.example', ap_id: 'https://far.example/users/bob',
                            inbox_url: 'https://far.example/users/bob/inbox')
  end
  let(:auth) do
    application = Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback',
                                                  confidential: false)
    token = Doorkeeper::AccessToken.create!(resource_owner_id: owner.id, application: application,
                                            scopes: 'read write', expires_in: 2.hours)
    { 'Authorization' => "Bearer #{token.token}" }
  end
  let(:remote_resolver) { instance_double(Search::RemoteResolverService, resolve_remote_account: nil) }

  before { allow(Search::RemoteResolverService).to receive(:new).and_return(remote_resolver) }

  def send_message(text)
    post '/api/v1/statuses', params: { status: "@bob@far.example #{text}", visibility: 'direct' }, headers: auth
    expect(response).to have_http_status(:created)
    response.parsed_body['id']
  end

  def last_status_ids
    get '/api/v1/conversations', headers: auth
    expect(response).to have_http_status(:ok)
    response.parsed_body.map { |conversation| conversation.dig('last_status', 'id') }
  end

  it 'shows the previous message as the last one after the last message is deleted' do
    first = send_message('first')
    second = send_message('second')
    expect(last_status_ids).to eq([second])

    delete "/api/v1/statuses/#{second}", headers: auth

    expect(last_status_ids).to eq([first])
  end

  it 'removes the conversation when its only message is deleted' do
    only = send_message('only')

    delete "/api/v1/statuses/#{only}", headers: auth

    expect(last_status_ids).to be_empty
  end

  context 'with a message from another server' do
    let(:verifier) { instance_double(HttpSignatureVerifier, verify!: true) }
    let(:headers) do
      { 'Content-Type' => 'application/activity+json',
        'Signature' => %(keyId="#{bob.ap_id}#main-key",algorithm="rsa-sha256",headers="(request-target) host date",signature="x") }
    end

    before { allow(HttpSignatureVerifier).to receive(:new).and_return(verifier) }

    it 'puts a message that names the recipient twice into the conversation' do
      note = { 'id' => 'https://far.example/notes/1', 'type' => 'Note', 'attributedTo' => bob.ap_id,
               'content' => '<p>hello</p>', 'to' => [owner.ap_id, owner.ap_id],
               'tag' => [{ 'type' => 'Mention', 'href' => owner.ap_id }] }
      create_activity = { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => "#{note['id']}/activity",
                          'type' => 'Create', 'actor' => bob.ap_id, 'object' => note, 'to' => note['to'] }

      post '/inbox', params: create_activity.to_json, headers: headers

      expect(response).to have_http_status(:accepted)
      expect(last_status_ids).to eq([ActivityPubObject.find_by!(ap_id: note['id']).id])
    end
  end
end
