# frozen_string_literal: true

require 'rails_helper'

# 返信のバックフィルは、相手のサーバへ取りに行く回数で区切る(取れなかったものも数える)。
# コレクションのページは、コレクションを示した投稿(contextならコレクション自身)と同じホストのものだけを取る
RSpec.describe BackfillRepliesJob do
  let(:remote_actor) { create(:actor, :remote) }
  let(:resolver) { instance_double(Search::RemoteResolverService) }

  def remote_note(ap_id, raw)
    create(:activity_pub_object, :note, actor: remote_actor, local: false,
                                        ap_id: ap_id, visibility: 'public', raw_data: raw.to_json)
  end

  def collection(items, **extra)
    { 'type' => 'OrderedCollection', 'orderedItems' => items }.merge(extra.transform_keys(&:to_s))
  end

  before do
    allow(Search::RemoteResolverService).to receive(:new).and_return(resolver)
    # 取りに行っても、どれも取れない
    allow(resolver).to receive(:resolve_remote_status).and_return(nil)
  end

  it 'stops trying once it has fetched as many times as allowed, even when nothing could be fetched' do
    items = (1..300).map { |i| "https://remote.example.com/notes/missing#{i}" }
    target = remote_note('https://remote.example.com/notes/1', context: 'https://remote.example.com/contexts/1')
    allow(ActivityPubHttpClient).to receive(:fetch_object).and_return(collection(items))

    described_class.perform_now(target.id)

    # コレクションを取りに行った1回も数える
    expect(resolver).to have_received(:resolve_remote_status).exactly(described_class::MAX_FETCHES - 1).times
  end

  it 'looks only at the first items of a page' do
    stub_const("#{described_class}::MAX_PAGE_ITEMS", 3)
    items = (1..10).map { |i| "https://remote.example.com/notes/item#{i}" }
    target = remote_note('https://remote.example.com/notes/2', context: 'https://remote.example.com/contexts/2')
    allow(ActivityPubHttpClient).to receive(:fetch_object).and_return(collection(items))

    described_class.perform_now(target.id)

    expect(resolver).to have_received(:resolve_remote_status).exactly(3).times
  end

  it 'does not follow the next page of a context collection to another host' do
    target = remote_note('https://remote.example.com/notes/3', context: 'https://remote.example.com/contexts/3')
    allow(ActivityPubHttpClient).to receive(:fetch_object)
      .with('https://remote.example.com/contexts/3')
      .and_return(collection(['https://remote.example.com/notes/4'], next: 'https://elsewhere.example/pages/2'))

    described_class.perform_now(target.id)

    expect(ActivityPubHttpClient).not_to have_received(:fetch_object).with('https://elsewhere.example/pages/2')
    expect(resolver).to have_received(:resolve_remote_status).with('https://remote.example.com/notes/4')
  end

  it 'does not fetch a replies collection on another host than the post' do
    target = remote_note('https://remote.example.com/notes/5', replies: 'https://elsewhere.example/notes/5/replies')
    allow(ActivityPubHttpClient).to receive(:fetch_object)

    described_class.perform_now(target.id)

    expect(ActivityPubHttpClient).not_to have_received(:fetch_object)
  end

  it 'follows the replies collection and its pages on the same host as the post' do
    target = remote_note('https://remote.example.com/notes/6', replies: 'https://remote.example.com/notes/6/replies')
    allow(ActivityPubHttpClient).to receive(:fetch_object)
      .with('https://remote.example.com/notes/6/replies')
      .and_return({ 'type' => 'Collection', 'first' => 'https://remote.example.com/notes/6/replies?page=1' })
    allow(ActivityPubHttpClient).to receive(:fetch_object)
      .with('https://remote.example.com/notes/6/replies?page=1')
      .and_return({ 'type' => 'CollectionPage', 'items' => ['https://other.example/notes/7'] })

    described_class.perform_now(target.id)

    # 返信そのものは、ほかのサーバの投稿でも取りに行く(MastodonのFetchAllRepliesServiceと同じ)
    expect(resolver).to have_received(:resolve_remote_status).with('https://other.example/notes/7')
  end

  describe '#quick_pass' do
    it 'does not fetch a replies collection on another host than the post' do
      target = remote_note('https://remote.example.com/notes/8', replies: 'https://elsewhere.example/notes/8/replies')
      allow(ActivityPubHttpClient).to receive(:fetch_object)

      created = described_class.new.quick_pass(target, deadline: 5.seconds.from_now)

      expect(created).to eq(0)
      expect(ActivityPubHttpClient).not_to have_received(:fetch_object)
    end
  end
end
