# frozen_string_literal: true

require 'rails_helper'

# フォローへのAccept/Rejectは、フォローの相手が送ってきたものだけを受け付ける(Mastodonと同じ)
RSpec.describe 'Accept and Reject of a follow', type: :request do
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:target) { create(:actor, :remote, domain: 'target.example', ap_id: 'https://target.example/users/target') }
  let(:stranger) { create(:actor, :remote, domain: 'stranger.example', ap_id: 'https://stranger.example/users/stranger') }
  let(:follow_id) { 'https://letter.test/users/owner/follows/1' }
  let!(:follow) do
    create(:follow, actor: owner, target_actor: target, accepted: false, follow_activity_ap_id: follow_id)
  end
  let(:verifier) { instance_double(HttpSignatureVerifier, verify!: true) }

  before { allow(HttpSignatureVerifier).to receive(:new).and_return(verifier) }

  def deliver(type, object, from:, path: '/inbox')
    activity = { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => "#{from.ap_id}/activities/#{SecureRandom.hex(4)}",
                 'type' => type, 'actor' => from.ap_id, 'object' => object }
    headers = { 'Content-Type' => 'application/activity+json',
                'Signature' => %(keyId="#{from.ap_id}#main-key",algorithm="rsa-sha256",headers="(request-target) host date",signature="x") }
    post path, params: activity.to_json, headers: headers
  end

  it 'accepts the follow when the followed account answers' do
    deliver('Accept', follow_id, from: target)

    expect(follow.reload).to be_accepted
    expect(follow.accepted_at).to be_present
  end

  it 'accepts the follow when the answer embeds the follow without a matching id' do
    deliver('Accept', { 'type' => 'Follow', 'actor' => owner.ap_id, 'object' => target.ap_id }, from: target)

    expect(follow.reload).to be_accepted
  end

  it 'ignores an Accept of the follow sent by someone else' do
    deliver('Accept', follow_id, from: stranger)

    expect(follow.reload).not_to be_accepted
  end

  it 'ignores a Reject of the follow sent by someone else' do
    deliver('Reject', follow_id, from: stranger)

    expect(Follow.exists?(follow.id)).to be(true)
  end

  it 'removes the follow when the followed account rejects it' do
    deliver('Reject', follow_id, from: target)

    expect(Follow.exists?(follow.id)).to be(false)
  end

  it 'does not bring back a relay the owner stopped following' do
    relay = create(:relay, state: 'idle', follow_activity_id: nil)

    deliver('Accept', { 'type' => 'Follow' }, from: stranger)

    expect(relay.reload.state).to eq('idle')
  end

  it 'does not bring back a relay the owner stopped following when the relay answers without an id' do
    relay = create(:relay, state: 'idle', inbox_url: 'https://relay.example/inbox', follow_activity_id: nil)
    relay_actor = create(:actor, :remote, domain: 'relay.example', ap_id: relay.actor_uri)

    deliver('Accept', { 'type' => 'Follow' }, from: relay_actor)

    expect(relay.reload.state).to eq('idle')
  end

  it 'applies the same rules through the personal inbox' do
    personal = "/users/#{owner.username}/inbox"

    deliver('Accept', follow_id, from: stranger, path: personal)
    expect(follow.reload).not_to be_accepted

    deliver('Accept', follow_id, from: target, path: personal)
    expect(follow.reload).to be_accepted
  end

  it 'does not accept when the embedded follow was made by another account' do
    other = create(:actor, username: 'other', local: true)

    deliver('Accept', { 'type' => 'Follow', 'actor' => other.ap_id, 'object' => target.ap_id }, from: target)

    expect(follow.reload).not_to be_accepted
  end

  it 'removes an accepted follow when the followed account rejects it later' do
    follow.accept!

    deliver('Reject', follow_id, from: target)

    expect(Follow.exists?(follow.id)).to be(false)
  end
end
