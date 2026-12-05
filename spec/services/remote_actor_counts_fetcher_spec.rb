# frozen_string_literal: true

require 'rails_helper'

# 他サーバのアカウントの投稿数・フォロー数・フォロワー数は、相手のコレクションの totalItems から読む
RSpec.describe RemoteActorCountsFetcher do
  include ActiveJob::TestHelper
  include ActiveSupport::Testing::TimeHelpers

  let(:actor) do
    create(:actor, :remote, ap_id: 'https://remote.example.com/users/alice',
                            outbox_url: 'https://remote.example.com/users/alice/outbox',
                            following_url: 'https://remote.example.com/users/alice/following',
                            followers_url: 'https://remote.example.com/users/alice/followers',
                            posts_count: 3, following_count: 4, followers_count: 5)
  end

  def serve(url, data)
    allow(ActivityPubHttpClient).to receive(:fetch_object).with(url).and_return(data)
  end

  def collection(total)
    { 'type' => 'OrderedCollection', 'totalItems' => total, 'first' => 'https://remote.example.com/page/1' }
  end

  describe '#sync' do
    it 'stores totalItems of the outbox, following and followers collections' do
      serve(actor.outbox_url, collection(1200))
      serve(actor.following_url, collection(340))
      serve(actor.followers_url, collection(5600))

      described_class.new.sync(actor)

      expect(actor.reload).to have_attributes(posts_count: 1200, following_count: 340, followers_count: 5600)
    end

    it 'stores zero when the collection says so' do
      serve(actor.outbox_url, collection(0))
      serve(actor.following_url, collection(0))
      serve(actor.followers_url, collection(0))

      described_class.new.sync(actor)

      expect(actor.reload).to have_attributes(posts_count: 0, following_count: 0, followers_count: 0)
    end

    it 'keeps the stored number when a collection cannot be fetched or hides its size' do
      serve(actor.outbox_url, collection(1200))
      serve(actor.following_url, nil)
      serve(actor.followers_url, { 'type' => 'OrderedCollection' })

      described_class.new.sync(actor)

      expect(actor.reload).to have_attributes(posts_count: 1200, following_count: 4, followers_count: 5)
    end

    it 'ignores a totalItems that is not a non-negative number' do
      serve(actor.outbox_url, collection('1200'))
      serve(actor.following_url, collection(-1))
      serve(actor.followers_url, 'not a collection')

      described_class.new.sync(actor)

      expect(actor.reload).to have_attributes(posts_count: 3, following_count: 4, followers_count: 5)
    end

    it 'ignores a totalItems too large to store, and still stores the others' do
      serve(actor.outbox_url, collection(1e30))
      serve(actor.following_url, collection(2**31))
      serve(actor.followers_url, collection(5600))

      expect(described_class.new.sync(actor)).to eq(followers_count: 5600)

      expect(actor.reload).to have_attributes(posts_count: 3, following_count: 4, followers_count: 5600)
    end

    it 'does not fetch a collection that has no usable URL' do
      actor.update_columns(following_url: nil, followers_url: 'ftp://remote.example.com/followers')
      serve(actor.outbox_url, collection(7))

      described_class.new.sync(actor)

      expect(ActivityPubHttpClient).to have_received(:fetch_object).once
      expect(actor.reload).to have_attributes(posts_count: 7, following_count: 4, followers_count: 5)
    end

    it 'does not change updated_at' do
      serve(actor.outbox_url, collection(1))
      serve(actor.following_url, collection(2))
      serve(actor.followers_url, collection(3))

      expect { described_class.new.sync(actor) }.not_to(change { actor.reload.updated_at })
    end

    it 'does nothing for a local account' do
      local = create(:actor, posts_count: 2)
      allow(ActivityPubHttpClient).to receive(:fetch_object)

      described_class.new.sync(local)

      expect(ActivityPubHttpClient).not_to have_received(:fetch_object)
      expect(local.reload.posts_count).to eq(2)
    end
  end

  describe '#sync_later_if_stale' do
    before { allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new) }

    it 'queues the job once per interval and never fetches in place' do
      allow(ActivityPubHttpClient).to receive(:fetch_object)

      expect { described_class.new.sync_later_if_stale(actor) }
        .to have_enqueued_job(FetchRemoteActorCountsJob).with(actor.id)
      expect { described_class.new.sync_later_if_stale(actor) }.not_to have_enqueued_job(FetchRemoteActorCountsJob)

      travel_to((described_class::REFRESH_INTERVAL + 1.minute).from_now) do
        expect { described_class.new.sync_later_if_stale(actor) }
          .to have_enqueued_job(FetchRemoteActorCountsJob).with(actor.id)
      end
      expect(ActivityPubHttpClient).not_to have_received(:fetch_object)
    end

    it 'does not queue the job right after the numbers were fetched' do
      allow(ActivityPubHttpClient).to receive(:fetch_object).and_return(nil)
      described_class.new.sync(actor)

      expect { described_class.new.sync_later_if_stale(actor) }.not_to have_enqueued_job(FetchRemoteActorCountsJob)
    end

    it 'queues the job again after an hour when no collection could be fetched' do
      allow(ActivityPubHttpClient).to receive(:fetch_object).and_return(nil)
      described_class.new.sync(actor)

      travel_to((described_class::RETRY_INTERVAL + 1.minute).from_now) do
        expect { described_class.new.sync_later_if_stale(actor) }
          .to have_enqueued_job(FetchRemoteActorCountsJob).with(actor.id)
      end
    end

    it 'waits the full interval when the collections were fetched but hide their sizes' do
      allow(ActivityPubHttpClient).to receive(:fetch_object).and_return({ 'type' => 'OrderedCollection' })
      described_class.new.sync(actor)

      travel_to((described_class::RETRY_INTERVAL + 1.minute).from_now) do
        expect { described_class.new.sync_later_if_stale(actor) }.not_to have_enqueued_job(FetchRemoteActorCountsJob)
      end
    end

    it 'forgets the attempt when the job cannot be queued, so the next call tries again' do
      allow(FetchRemoteActorCountsJob).to receive(:perform_later).and_raise(ActiveRecord::StatementTimeout)
      expect(described_class.new.sync_later_if_stale(actor)).to be_nil

      allow(FetchRemoteActorCountsJob).to receive(:perform_later).and_call_original
      expect { described_class.new.sync_later_if_stale(actor) }
        .to have_enqueued_job(FetchRemoteActorCountsJob).with(actor.id)
    end

    it 'does not queue the job for a local account' do
      expect { described_class.new.sync_later_if_stale(create(:actor)) }
        .not_to have_enqueued_job(FetchRemoteActorCountsJob)
    end
  end

  describe FetchRemoteActorCountsJob do
    it 'stores the numbers read from the collections' do
      allow(ActivityPubHttpClient).to receive(:fetch_object).and_return(collection(42))

      described_class.perform_now(actor.id)

      expect(actor.reload).to have_attributes(posts_count: 42, following_count: 42, followers_count: 42)
    end

    it 'does nothing for a local or missing account' do
      allow(ActivityPubHttpClient).to receive(:fetch_object)

      described_class.perform_now(create(:actor).id)
      described_class.perform_now(0)

      expect(ActivityPubHttpClient).not_to have_received(:fetch_object)
    end
  end
end
