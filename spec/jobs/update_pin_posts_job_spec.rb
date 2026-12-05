# frozen_string_literal: true

require 'rails_helper'

# 他サーバのアカウントのピン留め(featured コレクション)を取り直して、記録を合わせる
RSpec.describe UpdatePinPostsJob do
  let(:actor) do
    create(:actor, :remote, username: 'alice', ap_id: 'https://remote.example.com/users/alice',
                            featured_url: 'https://remote.example.com/users/alice/collections/featured')
  end
  let(:featured_url) { actor.featured_url }

  def note(id, author: actor.ap_id, to: ['https://www.w3.org/ns/activitystreams#Public'], tag: [])
    { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => id, 'type' => 'Note', 'attributedTo' => author,
      'content' => 'pinned', 'published' => Time.current.iso8601, 'to' => to, 'cc' => [], 'tag' => tag }
  end

  def actor_document(uri)
    { 'id' => uri, 'type' => 'Person', 'preferredUsername' => uri.split('/').last,
      'inbox' => "#{uri}/inbox", 'outbox' => "#{uri}/outbox", 'featured' => "#{uri}/collections/featured",
      'publicKey' => { 'id' => "#{uri}#main-key", 'owner' => uri, 'publicKeyPem' => 'PEM' } }
  end

  def collection(*items)
    { 'id' => featured_url, 'type' => 'OrderedCollection', 'totalItems' => items.size, 'orderedItems' => items }
  end

  def serve_collection(data)
    allow(ActivityPubHttpClient).to receive(:fetch_object).with(featured_url).and_return(data)
  end

  def serve(document)
    allow(ActivityPubHttpClient).to receive(:fetch_verified).with(document['id']).and_return(document)
  end

  def stored_note(id, author: actor, visibility: 'public')
    create(:activity_pub_object, :note, actor: author, local: false, ap_id: id, visibility: visibility)
  end

  def pinned_ap_ids
    actor.pinned_statuses.reload.map { |pin| pin.object.ap_id }
  end

  before do
    # 相手のサーバへは取りに行かない(取りに行く文書は、例ごとに用意する)
    allow(ActivityPubHttpClient).to receive_messages(fetch_object: nil, fetch_verified: nil)
  end

  describe 'replacing the pins' do
    let(:first_note) { stored_note('https://remote.example.com/users/alice/statuses/1') }
    let(:second_note) { stored_note('https://remote.example.com/users/alice/statuses/2') }
    let!(:first_pin) { create(:pinned_status, actor: actor, object: first_note, position: 0) }
    let!(:second_pin) { create(:pinned_status, actor: actor, object: second_note, position: 1) }

    it 'keeps the records of the posts that stay pinned' do
      serve_collection(collection(first_note.ap_id, second_note.ap_id))

      described_class.perform_now(actor.id)

      expect(actor.pinned_statuses.reload).to contain_exactly(first_pin, second_pin)
    end

    it 'replaces only the post that is no longer pinned' do
      third = note('https://remote.example.com/users/alice/statuses/3')
      serve(third)
      serve_collection(collection(third['id'], first_note.ap_id))

      described_class.perform_now(actor.id)

      expect(pinned_ap_ids).to contain_exactly(first_note.ap_id, third['id'])
      expect(actor.pinned_statuses).to include(first_pin)
    end

    it 'removes all the pins when the collection has become empty' do
      serve_collection(collection)

      described_class.perform_now(actor.id)

      expect(actor.pinned_statuses.reload).to be_empty
    end

    it 'keeps the pins when the collection cannot be fetched' do
      serve_collection(nil)

      described_class.perform_now(actor.id)

      expect(actor.pinned_statuses.reload).to contain_exactly(first_pin, second_pin)
    end

    it 'keeps the pins when the response is not a collection' do
      serve_collection('error' => 'Record not found')

      described_class.perform_now(actor.id)

      expect(actor.pinned_statuses.reload).to contain_exactly(first_pin, second_pin)
    end
  end

  describe 'choosing the posts' do
    it 'pins a new post by the account itself' do
      own = note('https://remote.example.com/users/alice/statuses/10')
      serve(own)
      serve_collection(collection(own['id']))

      described_class.perform_now(actor.id)

      expect(pinned_ap_ids).to eq([own['id']])
    end

    it 'does not fetch a collection on another host' do
      actor.update!(featured_url: 'https://other.example/users/alice/collections/featured')

      described_class.perform_now(actor.id)

      expect(ActivityPubHttpClient).not_to have_received(:fetch_object)
    end

    it 'ignores an item on another host without fetching it' do
      stranger = create(:actor, :remote, domain: 'other.example', ap_id: 'https://other.example/users/bob')
      foreign = note('https://other.example/users/bob/statuses/1', author: stranger.ap_id)
      serve(foreign)
      serve_collection(collection(foreign['id']))

      described_class.perform_now(actor.id)

      expect(ActivityPubHttpClient).not_to have_received(:fetch_verified).with(foreign['id'])
      expect(actor.pinned_statuses.reload).to be_empty
    end

    it 'ignores a new post by someone else without creating that account' do
      other_uri = 'https://remote.example.com/users/mallory'
      foreign = note("#{other_uri}/statuses/1", author: other_uri)
      serve(foreign)
      serve(actor_document(other_uri))
      serve_collection(collection(foreign['id']))
      # 作者を取りに行ってしまった場合に、名前解決をせず作れるようにしておく
      allow_any_instance_of(ActorFetcher).to receive(:validate_url_for_ssrf!).and_return(true)

      expect { described_class.perform_now(actor.id) }.not_to have_enqueued_job(described_class)

      expect(Actor.exists?(ap_id: other_uri)).to be(false)
      expect(ActivityPubObject.exists?(ap_id: foreign['id'])).to be(false)
      expect(actor.pinned_statuses.reload).to be_empty
    end

    it 'ignores a stored post by someone else' do
      someone = create(:actor, :remote, ap_id: 'https://remote.example.com/users/carol')
      theirs = stored_note('https://remote.example.com/users/carol/statuses/1', author: someone)
      serve_collection(collection(theirs.ap_id))

      described_class.perform_now(actor.id)

      expect(actor.pinned_statuses.reload).to be_empty
    end

    it 'ignores direct posts' do
      stored_direct = stored_note('https://remote.example.com/users/alice/statuses/20', visibility: 'direct')
      recipient = create(:actor)
      fetched_direct = note('https://remote.example.com/users/alice/statuses/21',
                            to: [recipient.ap_id], tag: [{ 'type' => 'Mention', 'href' => recipient.ap_id }])
      serve(fetched_direct)
      serve_collection(collection(stored_direct.ap_id, fetched_direct['id']))

      described_class.perform_now(actor.id)

      expect(actor.pinned_statuses.reload).to be_empty
      expect(ActivityPubObject.exists?(ap_id: fetched_direct['id'])).to be(false)
    end
  end

  describe 'paged collections' do
    let(:own) { note('https://remote.example.com/users/alice/statuses/30') }

    before { serve(own) }

    it 'reads the items of an embedded first page' do
      serve_collection('id' => featured_url, 'type' => 'OrderedCollection',
                       'first' => { 'type' => 'OrderedCollectionPage', 'orderedItems' => [own['id']] })

      described_class.perform_now(actor.id)

      expect(pinned_ap_ids).to eq([own['id']])
    end

    it 'fetches the first page on the same host but does not follow next' do
      first_page = "#{featured_url}?page=1"
      next_page = "#{featured_url}?page=2"
      serve_collection('id' => featured_url, 'type' => 'OrderedCollection', 'first' => first_page)
      allow(ActivityPubHttpClient).to receive(:fetch_object).with(first_page).and_return(
        'id' => first_page, 'type' => 'OrderedCollectionPage', 'next' => next_page, 'orderedItems' => [own['id']]
      )

      described_class.perform_now(actor.id)

      expect(pinned_ap_ids).to eq([own['id']])
      expect(ActivityPubHttpClient).not_to have_received(:fetch_object).with(next_page)
    end

    it 'does not fetch a first page on another host' do
      first_page = 'https://other.example/users/alice/collections/featured?page=1'
      serve_collection('id' => featured_url, 'type' => 'OrderedCollection', 'first' => first_page)

      described_class.perform_now(actor.id)

      expect(ActivityPubHttpClient).not_to have_received(:fetch_object).with(first_page)
    end
  end
end
