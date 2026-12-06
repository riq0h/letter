# frozen_string_literal: true

require 'rails_helper'

# 他サーバから届くブースト(Announce)は、公開・未収載の投稿と、ブーストした本人の投稿だけを受け付ける
# (MastodonのActivityPub::Activity::Announce#announceable?と同じ)
RSpec.describe 'Boosts from other servers and the audience of the boosted post', type: :request do
  include ActiveJob::TestHelper

  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:remote) { create(:actor, :remote, domain: 'remote.example', ap_id: 'https://remote.example/users/alice') }
  let(:verifier) { instance_double(HttpSignatureVerifier, verify!: true) }

  before { allow(HttpSignatureVerifier).to receive(:new).and_return(verifier) }

  def announce(object_uri, inbox: '/inbox')
    activity = { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => "#{remote.ap_id}/statuses/#{SecureRandom.hex(4)}/activity",
                 'type' => 'Announce', 'actor' => remote.ap_id, 'object' => object_uri,
                 'to' => ['https://www.w3.org/ns/activitystreams#Public'] }
    signature = %(keyId="#{remote.ap_id}#main-key",algorithm="rsa-sha256",headers="(request-target) host date",signature="x")
    post inbox, params: activity.to_json, headers: { 'Content-Type' => 'application/activity+json', 'Signature' => signature }
  end

  def reblog_notifications
    Notification.where(account: owner, from_account: remote, notification_type: 'reblog')
  end

  it 'records a boost of a public post, with a notification and the count' do
    status = create(:activity_pub_object, actor: owner)

    announce(status.ap_id)

    expect(response).to have_http_status(:accepted)
    expect(Reblog.exists?(actor: remote, object: status)).to be(true)
    expect(status.reload.reblogs_count).to eq(1)
    expect(reblog_notifications.count).to eq(1)
  end

  it 'ignores a boost of a followers-only post' do
    status = create(:activity_pub_object, :private, actor: owner)

    announce(status.ap_id)

    expect(response).to have_http_status(:accepted)
    expect(Reblog.exists?(actor: remote, object: status)).to be(false)
    expect(status.reload.reblogs_count).to eq(0)
    expect(reblog_notifications).to be_empty
  end

  it 'ignores a boost of a direct message, also when it comes to the personal inbox' do
    status = create(:activity_pub_object, :direct, actor: owner)

    announce(status.ap_id, inbox: "/users/#{owner.username}/inbox")

    expect(response).to have_http_status(:accepted)
    expect(Reblog.exists?(actor: remote, object: status)).to be(false)
    expect(reblog_notifications).to be_empty
  end

  context 'when the booster is followed' do
    let(:author) { create(:actor, :remote, domain: 'other.example', ap_id: 'https://other.example/users/carol') }

    before { create(:follow, actor: owner, target_actor: remote, accepted: true) }

    it "ignores a boost of someone else's followers-only post" do
      status = create(:activity_pub_object, :remote, :private, actor: author, ap_id: 'https://other.example/notes/1')

      announce(status.ap_id)

      expect(Reblog.exists?(actor: remote, object: status)).to be(false)
    end

    it "records the booster's own followers-only post" do
      status = create(:activity_pub_object, :remote, :private, actor: remote, ap_id: 'https://remote.example/notes/1')

      announce(status.ap_id)

      expect(Reblog.exists?(actor: remote, object: status)).to be(true)
    end

    it 'ignores a fetched post that turns out to be followers-only' do
      note_uri = 'https://other.example/notes/2'
      resolver = instance_double(Search::RemoteResolverService)
      allow(Search::RemoteResolverService).to receive(:new).and_return(resolver)
      allow(resolver).to receive(:resolve_remote_status).with(note_uri, temporary_failure: true) do
        create(:activity_pub_object, :remote, :private, actor: author, ap_id: note_uri)
      end

      perform_enqueued_jobs(only: ReblogFetchJob) { announce(note_uri) }

      expect(ActivityPubObject.exists?(ap_id: note_uri)).to be(true)
      expect(Reblog.where(actor: remote)).to be_empty
    end
  end
end
