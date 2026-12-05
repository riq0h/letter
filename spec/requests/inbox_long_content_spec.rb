# frozen_string_literal: true

require 'rails_helper'

# 他サーバの長い投稿も受け取る(本文の長さの上限は自分の投稿にだけ当てる。Mastodonと同じ)
RSpec.describe 'Long posts from other servers', type: :request do
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:remote) { create(:actor, :remote, domain: 'remote.example', ap_id: 'https://remote.example/users/alice') }
  let(:verifier) { instance_double(HttpSignatureVerifier, verify!: true) }
  let(:long_content) { "<p>#{'a' * 12_000}</p>" }

  before do
    allow(HttpSignatureVerifier).to receive(:new).and_return(verifier)
    create(:follow, :accepted, actor: owner, target_actor: remote)
  end

  def deliver(type, object)
    activity = { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => "#{remote.ap_id}/activities/#{SecureRandom.hex(4)}",
                 'type' => type, 'actor' => remote.ap_id, 'object' => object }
    signature = %(keyId="#{remote.ap_id}#main-key",algorithm="rsa-sha256",headers="(request-target) host date",signature="x")
    post '/inbox', params: activity.to_json,
                   headers: { 'Content-Type' => 'application/activity+json', 'Signature' => signature }
  end

  def note(content)
    { 'id' => 'https://remote.example/notes/1', 'type' => 'Note', 'attributedTo' => remote.ap_id, 'content' => content,
      'to' => ['https://www.w3.org/ns/activitystreams#Public'], 'published' => Time.current.iso8601 }
  end

  it 'stores a remote post longer than the local limit' do
    deliver('Create', note(long_content))

    expect(response).to have_http_status(:accepted)
    expect(ActivityPubObject.find_by(ap_id: 'https://remote.example/notes/1')&.content&.length).to be > 10_000
  end

  it 'applies a remote edit that makes the post longer than the local limit' do
    create(:activity_pub_object, :remote, actor: remote, ap_id: 'https://remote.example/notes/1', content: '<p>short</p>')

    deliver('Update', note(long_content).merge('updated' => Time.current.iso8601))

    expect(response).to have_http_status(:accepted)
    expect(ActivityPubObject.find_by(ap_id: 'https://remote.example/notes/1').content.length).to be > 10_000
  end

  it 'still limits the length of local posts' do
    post = build(:activity_pub_object, actor: owner, local: true, content: 'a' * 10_001)

    expect(post).not_to be_valid
  end
end
