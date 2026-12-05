# frozen_string_literal: true

require 'rails_helper'

# 同じ相手からFollowが再び届いたときの扱い(Mastodonと同じ)
RSpec.describe 'A Follow sent again by the same account', type: :request do
  include ActiveJob::TestHelper

  let(:owner) { create(:actor, username: 'owner', local: true, manually_approves_followers: true) }
  let(:remote) { create(:actor, :remote, domain: 'remote.example', ap_id: 'https://remote.example/users/alice') }
  let(:verifier) { instance_double(HttpSignatureVerifier, verify!: true) }

  before { allow(HttpSignatureVerifier).to receive(:new).and_return(verifier) }

  def follow_again(id)
    activity = { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => id, 'type' => 'Follow',
                 'actor' => remote.ap_id, 'object' => owner.ap_id }
    signature = %(keyId="#{remote.ap_id}#main-key",algorithm="rsa-sha256",headers="(request-target) host date",signature="x")
    post "/users/#{owner.username}/inbox", params: activity.to_json,
                                           headers: { 'Content-Type' => 'application/activity+json', 'Signature' => signature }
  end

  it 'keeps a pending request pending and remembers the new id' do
    follow = create(:follow, actor: remote, target_actor: owner, accepted: false,
                             ap_id: 'https://remote.example/follows/1', follow_activity_ap_id: 'https://remote.example/follows/1')

    expect { follow_again('https://remote.example/follows/2') }.not_to have_enqueued_job(SendAcceptJob)

    follow.reload
    expect(follow).not_to be_accepted
    expect(follow.follow_activity_ap_id).to eq('https://remote.example/follows/2')
    expect(follow.ap_id).to eq('https://remote.example/follows/2')
  end

  it 'sends the Accept again for an accepted follow, without a new notification' do
    follow = create(:follow, actor: remote, target_actor: owner, accepted: true,
                             ap_id: 'https://remote.example/follows/1', follow_activity_ap_id: 'https://remote.example/follows/1')

    notifications_before = Notification.count

    expect { follow_again('https://remote.example/follows/2') }.to have_enqueued_job(SendAcceptJob)

    expect(Notification.count).to eq(notifications_before)
    expect(follow.reload.follow_activity_ap_id).to eq('https://remote.example/follows/2')
  end
end
