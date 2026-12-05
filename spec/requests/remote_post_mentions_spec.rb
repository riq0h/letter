# frozen_string_literal: true

require 'rails_helper'

# 他サーバの投稿をAPIで見ると、mentions にメンションされた人が全員出る。クライアントは、ここから
# 返信の宛先を補う(Mastodonと同じ)
RSpec.describe 'Mentions of posts from other servers', type: :request do
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:remote) { create(:actor, :remote, domain: 'remote.example', ap_id: 'https://remote.example/users/alice') }
  let(:bob) { create(:actor, :remote, username: 'bob', domain: 'other.example', ap_id: 'https://other.example/users/bob') }
  let(:verifier) { instance_double(HttpSignatureVerifier, verify!: true) }

  before { allow(HttpSignatureVerifier).to receive(:new).and_return(verifier) }

  it 'lists every mentioned account, not only the user of this server' do
    note = { 'id' => 'https://remote.example/notes/1', 'type' => 'Note', 'attributedTo' => remote.ap_id,
             'content' => '<p>Hi both</p>', 'to' => ['https://www.w3.org/ns/activitystreams#Public'],
             'published' => Time.current.iso8601,
             'tag' => [{ 'type' => 'Mention', 'href' => owner.ap_id }, { 'type' => 'Mention', 'href' => bob.ap_id }] }
    activity = { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => "#{remote.ap_id}/activities/1",
                 'type' => 'Create', 'actor' => remote.ap_id, 'object' => note }
    signature = %(keyId="#{remote.ap_id}#main-key",algorithm="rsa-sha256",headers="(request-target) host date",signature="x")
    post '/inbox', params: activity.to_json, headers: { 'Content-Type' => 'application/activity+json', 'Signature' => signature }

    get "/api/v1/statuses/#{ActivityPubObject.find_by(ap_id: note['id']).id}"

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body['mentions'].pluck('acct')).to contain_exactly('owner', 'bob@other.example')
  end
end
