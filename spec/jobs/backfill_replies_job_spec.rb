# frozen_string_literal: true

require 'rails_helper'

RSpec.describe BackfillRepliesJob do
  let(:remote_actor) { create(:actor, :remote) }

  def remote_note(ap_id, raw)
    create(:activity_pub_object, :note, actor: remote_actor, local: false,
                                        ap_id: ap_id, visibility: 'public', raw_data: raw.to_json)
  end

  it 'prefers the FEP-7888 context collection and resolves unknown members' do
    target = remote_note('https://remote.example.com/notes/1',
                         context: 'https://remote.example.com/contexts/abc',
                         replies: 'https://remote.example.com/notes/1/replies')
    collection = {
      'type' => 'OrderedCollection',
      'orderedItems' => [
        'https://remote.example.com/notes/1', # 既知 → スキップ
        'https://remote.example.com/notes/2',
        'https://remote.example.com/notes/3'
      ]
    }
    allow(ActivityPubHttpClient).to receive(:fetch_object)
      .with('https://remote.example.com/contexts/abc').and_return(collection)
    resolver = instance_double(Search::RemoteResolverService)
    allow(Search::RemoteResolverService).to receive(:new).and_return(resolver)
    allow(resolver).to receive(:resolve_remote_status).and_return(nil)

    described_class.perform_now(target.id)

    expect(resolver).to have_received(:resolve_remote_status).with('https://remote.example.com/notes/2')
    expect(resolver).to have_received(:resolve_remote_status).with('https://remote.example.com/notes/3')
    expect(resolver).not_to have_received(:resolve_remote_status).with('https://remote.example.com/notes/1')
  end

  it 'falls back to the replies collection (inline first page) when no context exists' do
    target = remote_note('https://remote.example.com/notes/10',
                         replies: {
                           'type' => 'Collection',
                           'first' => { 'type' => 'CollectionPage',
                                        'items' => ['https://remote.example.com/notes/11'] }
                         })
    resolver = instance_double(Search::RemoteResolverService)
    allow(Search::RemoteResolverService).to receive(:new).and_return(resolver)
    allow(resolver).to receive(:resolve_remote_status).and_return(nil)

    described_class.perform_now(target.id)

    expect(resolver).to have_received(:resolve_remote_status).with('https://remote.example.com/notes/11')
  end

  it 'does nothing for local statuses' do
    local = create(:activity_pub_object, :note, actor: create(:actor, local: true))
    allow(ActivityPubHttpClient).to receive(:fetch_object)

    described_class.perform_now(local.id)

    expect(ActivityPubHttpClient).not_to have_received(:fetch_object)
  end

  describe '#quick_pass (同期クイックパス)' do
    it 'resolves unknown replies within the deadline and returns the created count' do
      target = remote_note('https://remote.example.com/notes/30',
                           context: 'https://remote.example.com/contexts/q')
      collection = { 'type' => 'OrderedCollection',
                     'orderedItems' => ['https://remote.example.com/notes/30',
                                        'https://remote.example.com/notes/31'] }
      reply_json = { 'id' => 'https://remote.example.com/notes/31', 'type' => 'Note' }
      allow(ActivityPubHttpClient).to receive(:fetch_object)
        .with('https://remote.example.com/contexts/q', timeout: 4).and_return(collection)
      # 個々の投稿は名義を検証して取得する
      allow(ActivityPubHttpClient).to receive(:fetch_verified)
        .with('https://remote.example.com/notes/31', timeout: 4).and_return(reply_json)
      resolver = Search::RemoteResolverService.new
      allow(Search::RemoteResolverService).to receive(:new).and_return(resolver)
      allow(resolver).to receive(:create_remote_object).with(reply_json)
                                                       .and_return(instance_double(ActivityPubObject))

      created = described_class.new.quick_pass(target, deadline: 5.seconds.from_now)

      expect(created).to eq(1)
    end

    it 'creates nothing when the deadline has already passed' do
      target = remote_note('https://remote.example.com/notes/40',
                           context: 'https://remote.example.com/contexts/late')
      collection = { 'type' => 'OrderedCollection',
                     'orderedItems' => ['https://remote.example.com/notes/41'] }
      allow(ActivityPubHttpClient).to receive(:fetch_object).and_return(collection)
      resolver = Search::RemoteResolverService.new
      allow(Search::RemoteResolverService).to receive(:new).and_return(resolver)
      allow(resolver).to receive(:create_remote_object)

      created = described_class.new.quick_pass(target, deadline: 1.second.ago)

      expect(created).to eq(0)
      expect(resolver).not_to have_received(:create_remote_object)
    end

    # quick_pass の戻り値と、かかった秒数を返す
    def quick_pass_seconds(target, budget:)
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      created = described_class.new.quick_pass(target, deadline: Time.current + budget)
      [created, Process.clock_gettime(Process::CLOCK_MONOTONIC) - started]
    end

    it 'returns around the deadline without going on to the replies when the context collection is slow' do
      target = remote_note('https://remote.example.com/notes/50',
                           context: 'https://remote.example.com/contexts/slow',
                           replies: 'https://remote.example.com/notes/50/replies')
      allow(ActivityPubHttpClient).to receive(:fetch_object) do |url, **|
        sleep 3 if url == 'https://remote.example.com/contexts/slow'
        nil
      end

      created, seconds = quick_pass_seconds(target, budget: 0.2)

      expect(created).to eq(0)
      expect(seconds).to be < 1.5
      expect(ActivityPubHttpClient).not_to have_received(:fetch_object)
        .with('https://remote.example.com/notes/50/replies', any_args)
    end

    it 'returns around the deadline when the collection is quick but its first page is slow' do
      target = remote_note('https://remote.example.com/notes/60',
                           context: 'https://remote.example.com/contexts/paged')
      allow(ActivityPubHttpClient).to receive(:fetch_object) do |url, **|
        if url == 'https://remote.example.com/contexts/paged'
          { 'type' => 'OrderedCollection', 'first' => 'https://remote.example.com/contexts/paged?page=1' }
        else
          sleep 3
          { 'type' => 'OrderedCollectionPage', 'orderedItems' => ['https://remote.example.com/notes/61'] }
        end
      end

      created, seconds = quick_pass_seconds(target, budget: 0.2)

      expect(created).to eq(0)
      expect(seconds).to be < 1.5
      expect(ActivityPubHttpClient).to have_received(:fetch_object)
        .with('https://remote.example.com/contexts/paged?page=1', any_args)
    end

    it 'returns around the deadline when the context cannot be read and the replies collection is slow' do
      target = remote_note('https://remote.example.com/notes/70',
                           context: 'https://remote.example.com/contexts/missing',
                           replies: 'https://remote.example.com/notes/70/replies')
      allow(ActivityPubHttpClient).to receive(:fetch_object) do |url, **|
        sleep 3 if url == 'https://remote.example.com/notes/70/replies'
        nil
      end

      created, seconds = quick_pass_seconds(target, budget: 0.2)

      expect(created).to eq(0)
      expect(seconds).to be < 1.5
      expect(ActivityPubHttpClient).to have_received(:fetch_object)
        .with('https://remote.example.com/notes/70/replies', any_args)
    end
  end

  it 'stops resolving once the item budget is exhausted' do
    items = (1..60).map { |i| "https://remote.example.com/notes/x#{i}" }
    target = remote_note('https://remote.example.com/notes/20',
                         context: 'https://remote.example.com/contexts/big')
    allow(ActivityPubHttpClient).to receive(:fetch_object)
      .and_return({ 'type' => 'OrderedCollection', 'orderedItems' => items })
    resolver = instance_double(Search::RemoteResolverService)
    allow(Search::RemoteResolverService).to receive(:new).and_return(resolver)
    allow(resolver).to receive(:resolve_remote_status) { instance_double(ActivityPubObject, raw_data: '{}') }

    described_class.perform_now(target.id)

    expect(resolver).to have_received(:resolve_remote_status).exactly(described_class::MAX_ITEMS).times
  end
end
