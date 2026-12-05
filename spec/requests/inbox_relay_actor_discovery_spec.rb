# frozen_string_literal: true

require 'rails_helper'

# アクターを /actor 以外に置くリレー。購読の申し込みへの応答(Accept)を申し込みのidで見分け(Mastodonと同じ)、
# 応答したアクターをリレーのアクターとして覚える
RSpec.describe 'A relay whose actor is not at /actor', type: :request do
  include ActiveJob::TestHelper

  let(:relay_actor_uri) { 'https://relay.example.com/relay' }
  let(:follow_id) { 'https://test.example.com/users/admin#follows/relay/4567' }
  let!(:relay) do
    create(:relay, :pending, inbox_url: 'https://relay.example.com/relay/inbox', follow_activity_id: follow_id)
  end
  let!(:local_actor) { create(:actor) }
  let(:verifier) { instance_double(HttpSignatureVerifier, verify!: true) }

  before do
    create(:actor, :remote, domain: 'relay.example.com', ap_id: relay_actor_uri)
    allow(HttpSignatureVerifier).to receive(:new).and_return(verifier)
  end

  def deliver(type, object, actor: relay_actor_uri)
    activity = { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => "#{actor}/activities/#{SecureRandom.hex(4)}",
                 'type' => type, 'actor' => actor, 'object' => object }
    signature = %(keyId="#{actor}#main-key",algorithm="rsa-sha256",headers="(request-target) host date",signature="x")
    post '/inbox', params: activity.to_json, headers: { 'Content-Type' => 'application/activity+json', 'Signature' => signature }
  end

  def embedded_follow
    { 'id' => follow_id, 'type' => 'Follow', 'actor' => local_actor.ap_id,
      'object' => 'https://www.w3.org/ns/activitystreams#Public' }
  end

  it 'starts the subscription on the Accept, and remembers the actor that accepted' do
    deliver('Accept', embedded_follow)

    expect(response).to have_http_status(:accepted)
    expect(relay.reload).to be_accepted
    expect(relay.actor_uri).to eq(relay_actor_uri)
  end

  it 'recognizes the posts the relay passes on after accepting' do
    deliver('Accept', embedded_follow)

    expect { deliver('Announce', 'https://origin.example/notes/1') }
      .to have_enqueued_job(FetchForwardedObjectJob).with('https://origin.example/notes/1', nil, relay.id)
  end

  it 'does not take an Accept for the relay from an account on another server' do
    other = create(:actor, :remote, domain: 'other.example', ap_id: 'https://other.example/users/mallory')

    deliver('Accept', embedded_follow, actor: other.ap_id)

    expect(relay.reload).to be_pending
    expect(relay.read_attribute(:actor_uri)).to be_nil
  end
end
