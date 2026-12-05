# frozen_string_literal: true

require 'rails_helper'

# 他サーバから届くピン留めの追加・解除(featured コレクションへの Add・Remove)
RSpec.describe 'Pinned posts from other servers', type: :request do
  include ActiveJob::TestHelper

  let(:sender) do
    create(:actor, :remote, username: 'alice', ap_id: 'https://remote.example.com/users/alice',
                            featured_url: 'https://remote.example.com/users/alice/collections/featured')
  end
  let(:local_actor) { create(:actor) }
  let(:verifier) { instance_double(HttpSignatureVerifier, verify!: true) }
  let(:headers) do
    { 'Content-Type' => 'application/activity+json',
      'Signature' => %(keyId="#{sender.ap_id}#main-key",algorithm="rsa-sha256",headers="(request-target) host date",signature="x") }
  end
  let(:own_note) { stored_note("#{sender.ap_id}/statuses/1", sender) }
  let(:someone) { create(:actor, :remote, username: 'carol', ap_id: 'https://remote.example.com/users/carol') }
  let(:their_note) { stored_note("#{someone.ap_id}/statuses/1", someone) }
  let(:wrong_target) { 'https://remote.example.com/users/carol/collections/featured' }

  def stored_note(id, author)
    create(:activity_pub_object, :note, actor: author, local: false, ap_id: id)
  end

  def deliver(type, object, target: sender.featured_url)
    activity = { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => "#{sender.ap_id}#pins/#{SecureRandom.hex(4)}",
                 'type' => type, 'actor' => sender.ap_id, 'object' => object, 'target' => target }
    post "/users/#{local_actor.username}/inbox", params: activity.to_json, headers: headers
  end

  def pinned_notes
    sender.pinned_statuses.reload.map(&:object)
  end

  before do
    allow(HttpSignatureVerifier).to receive(:new).and_return(verifier)
    # 相手のサーバへは取りに行かない(取りに行く文書は、例ごとに用意する)
    allow(ActivityPubHttpClient).to receive_messages(fetch_object: nil, fetch_verified: nil)
  end

  describe 'Add' do
    it "pins the sender's own post" do
      deliver('Add', own_note.ap_id)

      expect(response).to have_http_status(:accepted)
      expect(pinned_notes).to eq([own_note])
    end

    it 'puts the new pin after the largest position, even when a pin in between has been removed' do
      create(:pinned_status, actor: sender, object: stored_note("#{sender.ap_id}/statuses/2", sender), position: 0)
      create(:pinned_status, actor: sender, object: stored_note("#{sender.ap_id}/statuses/3", sender), position: 2)

      deliver('Add', own_note.ap_id)

      expect(sender.pinned_statuses.find_by(object: own_note)&.position).to eq(3)
      expect(sender.pinned_statuses.ordered.first.object).to eq(own_note)
    end

    it "ignores a target other than the sender's featured collection" do
      deliver('Add', own_note.ap_id, target: wrong_target)

      expect(response).to have_http_status(:accepted)
      expect(pinned_notes).to be_empty
    end

    it 'ignores a stored post by someone else' do
      deliver('Add', their_note.ap_id)

      expect(response).to have_http_status(:accepted)
      expect(pinned_notes).to be_empty
    end

    it 'ignores an unknown post by someone else without creating that account' do
      other_uri = 'https://remote.example.com/users/mallory'
      note_uri = "#{other_uri}/statuses/1"
      allow(ActivityPubHttpClient).to receive(:fetch_verified).with(note_uri).and_return(
        'id' => note_uri, 'type' => 'Note', 'attributedTo' => other_uri, 'content' => 'x',
        'published' => Time.current.iso8601, 'to' => ['https://www.w3.org/ns/activitystreams#Public']
      )
      allow(ActivityPubHttpClient).to receive(:fetch_verified).with(other_uri).and_return(
        'id' => other_uri, 'type' => 'Person', 'preferredUsername' => 'mallory', 'inbox' => "#{other_uri}/inbox",
        'outbox' => "#{other_uri}/outbox", 'featured' => "#{other_uri}/collections/featured",
        'publicKey' => { 'id' => "#{other_uri}#main-key", 'owner' => other_uri, 'publicKeyPem' => 'PEM' }
      )
      # 作者を取りに行ってしまった場合に、名前解決をせず作れるようにしておく
      allow_any_instance_of(ActorFetcher).to receive(:validate_url_for_ssrf!).and_return(true)

      expect { deliver('Add', note_uri) }.not_to have_enqueued_job(UpdatePinPostsJob)
      perform_enqueued_jobs(only: FetchPinnedStatusJob)

      expect(response).to have_http_status(:accepted)
      expect(Actor.exists?(ap_id: other_uri)).to be(false)
      expect(pinned_notes).to be_empty
    end

    it 'fetches an unknown post of the sender in a job, not while receiving, and pins it' do
      note_uri = "#{sender.ap_id}/statuses/9"
      allow(ActivityPubHttpClient).to receive(:fetch_verified).with(note_uri).and_return(
        'id' => note_uri, 'type' => 'Note', 'attributedTo' => sender.ap_id, 'content' => 'x',
        'published' => Time.current.iso8601, 'to' => ['https://www.w3.org/ns/activitystreams#Public']
      )

      expect { deliver('Add', note_uri) }.to have_enqueued_job(FetchPinnedStatusJob).with(sender.id, note_uri)
      expect(response).to have_http_status(:accepted)
      expect(ActivityPubHttpClient).not_to have_received(:fetch_verified)
      expect(pinned_notes).to be_empty

      perform_enqueued_jobs(only: FetchPinnedStatusJob)

      expect(pinned_notes.map(&:ap_id)).to eq([note_uri])
    end

    it 'does not fetch a post on another server' do
      expect { deliver('Add', 'https://elsewhere.example/statuses/1') }.not_to have_enqueued_job(FetchPinnedStatusJob)

      expect(response).to have_http_status(:accepted)
      expect(pinned_notes).to be_empty
    end
  end

  describe 'Remove' do
    it "unpins the sender's own post" do
      create(:pinned_status, actor: sender, object: own_note)

      deliver('Remove', own_note.ap_id)

      expect(response).to have_http_status(:accepted)
      expect(pinned_notes).to be_empty
    end

    it "ignores a target other than the sender's featured collection" do
      create(:pinned_status, actor: sender, object: own_note)

      deliver('Remove', own_note.ap_id, target: wrong_target)

      expect(response).to have_http_status(:accepted)
      expect(pinned_notes).to eq([own_note])
    end

    it 'ignores a post by someone else' do
      create(:pinned_status, actor: sender, object: their_note)

      deliver('Remove', their_note.ap_id)

      expect(response).to have_http_status(:accepted)
      expect(pinned_notes).to eq([their_note])
    end
  end
end
