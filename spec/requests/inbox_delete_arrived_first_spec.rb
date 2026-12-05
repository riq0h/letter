# frozen_string_literal: true

require 'rails_helper'

# 投稿の削除(Delete)が、その投稿のCreateより先に届いたときの扱い
# (MastodonのActivityPub::Activity#delete_later! と delete_arrived_first? と同じ。覚えておくのは12時間)
RSpec.describe 'A Delete that arrives before the Create of the post', type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:remote) { create(:actor, :remote, domain: 'remote.example', ap_id: 'https://remote.example/users/alice') }
  let(:verifier) { instance_double(HttpSignatureVerifier, verify!: true) }
  let(:note_uri) { 'https://remote.example/users/alice/statuses/1' }
  let(:note) do
    { 'id' => note_uri, 'type' => 'Note', 'attributedTo' => remote.ap_id, 'content' => '<p>hello</p>',
      'to' => ['https://www.w3.org/ns/activitystreams#Public'], 'published' => Time.current.iso8601 }
  end

  before do
    allow(HttpSignatureVerifier).to receive(:new).and_return(verifier)
    # 削除を覚えておけるよう、値を保存するキャッシュにする
    allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
    create(:follow, actor: owner, target_actor: remote, accepted: true)
  end

  def deliver(type, object, actor: remote)
    activity = { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => "#{actor.ap_id}#activities/#{SecureRandom.hex(4)}",
                 'type' => type, 'actor' => actor.ap_id, 'object' => object }
    signature = %(keyId="#{actor.ap_id}#main-key",algorithm="rsa-sha256",headers="(request-target) host date",signature="x")
    post '/inbox', params: activity.to_json, headers: { 'Content-Type' => 'application/activity+json', 'Signature' => signature }
  end

  it 'does not store a post whose Delete arrived first' do
    deliver('Delete', { 'id' => note_uri, 'type' => 'Tombstone' })
    deliver('Create', note)

    expect(response).to have_http_status(:accepted)
    expect(ActivityPubObject.exists?(ap_id: note_uri)).to be(false)
  end

  it 'does not store again a deleted post whose Create is delivered once more' do
    deliver('Create', note)
    expect(ActivityPubObject.exists?(ap_id: note_uri)).to be(true)

    deliver('Delete', note_uri)
    deliver('Create', note)

    expect(ActivityPubObject.exists?(ap_id: note_uri)).to be(false)
  end

  it 'stores the post when its Create arrives after the Delete has been forgotten' do
    deliver('Delete', note_uri)

    travel(13.hours) { deliver('Create', note) }

    expect(ActivityPubObject.exists?(ap_id: note_uri)).to be(true)
  end

  it 'is not affected by a Delete for the post from an account on another server' do
    other = create(:actor, :remote, domain: 'other.example', ap_id: 'https://other.example/users/mallory')

    deliver('Delete', note_uri, actor: other)
    deliver('Create', note)

    expect(ActivityPubObject.exists?(ap_id: note_uri)).to be(true)
  end
end
