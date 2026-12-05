# frozen_string_literal: true

require 'rails_helper'

# 取り直しの結果は、コレクションを取得できなかった(nil)のか、ピン留めが無い([])のかを区別して返す
RSpec.describe FeaturedCollectionFetcher do
  subject(:fetcher) { described_class.new }

  let(:actor) do
    create(:actor, :remote, username: 'alice', ap_id: 'https://remote.example.com/users/alice',
                            featured_url: 'https://remote.example.com/users/alice/collections/featured')
  end

  before { allow(ActivityPubHttpClient).to receive_messages(fetch_object: nil, fetch_verified: nil) }

  describe '#sync' do
    it 'returns nil when the collection cannot be fetched' do
      expect(fetcher.sync(actor)).to be_nil
    end

    it 'returns nil when the response is not a collection' do
      allow(ActivityPubHttpClient).to receive(:fetch_object).with(actor.featured_url).and_return('error' => 'Not found')

      expect(fetcher.sync(actor)).to be_nil
    end

    it 'returns an empty array when the collection has no valid items' do
      allow(ActivityPubHttpClient).to receive(:fetch_object).with(actor.featured_url).and_return(
        'type' => 'OrderedCollection', 'orderedItems' => ['https://other.example/users/bob/statuses/1']
      )

      expect(fetcher.sync(actor)).to eq([])
    end

    it 'returns the pinned posts' do
      own = create(:activity_pub_object, :note, actor: actor, local: false,
                                                ap_id: 'https://remote.example.com/users/alice/statuses/1')
      allow(ActivityPubHttpClient).to receive(:fetch_object).with(actor.featured_url).and_return(
        'type' => 'OrderedCollection', 'orderedItems' => [own.ap_id]
      )

      expect(fetcher.sync(actor)).to eq([own])
    end
  end
end
