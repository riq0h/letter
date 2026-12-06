# frozen_string_literal: true

require 'rails_helper'

# contextのコレクションを読めないサーバ(参照できないcontextのURLを出す実装がある)の投稿では、repliesを辿る
RSpec.describe BackfillRepliesJob do
  let(:remote_actor) { create(:actor, :remote) }
  let(:resolver) { instance_double(Search::RemoteResolverService, resolve_remote_status: nil) }
  let(:target) do
    create(:activity_pub_object, :note, actor: remote_actor, local: false, ap_id: 'https://remote.example.com/notes/1',
                                        visibility: 'public',
                                        raw_data: { context: 'https://remote.example.com/contexts/unreadable',
                                                    replies: 'https://remote.example.com/notes/1/replies' }.to_json)
  end
  let(:replies) { { 'type' => 'Collection', 'items' => ['https://remote.example.com/notes/2'] } }

  before do
    allow(Search::RemoteResolverService).to receive(:new).and_return(resolver)
    allow(ActivityPubHttpClient).to receive(:fetch_object) do |url, **|
      url == 'https://remote.example.com/notes/1/replies' ? replies : nil
    end
  end

  it 'follows the replies collection in the background job' do
    described_class.perform_now(target.id)

    expect(resolver).to have_received(:resolve_remote_status).with('https://remote.example.com/notes/2')
  end

  it 'uses the replies collection in the quick pass' do
    reply_json = { 'id' => 'https://remote.example.com/notes/2', 'type' => 'Note' }
    allow(ActivityPubHttpClient).to receive(:fetch_verified).and_return(reply_json)
    allow(resolver).to receive(:import_fetched_status).and_return(instance_double(ActivityPubObject))

    created = described_class.new.quick_pass(target, deadline: 5.seconds.from_now)

    expect(created).to eq(1)
    expect(ActivityPubHttpClient).to have_received(:fetch_verified).with('https://remote.example.com/notes/2', timeout: 4)
  end

  it 'does not go on to the replies collection in the quick pass once the deadline has passed' do
    created = described_class.new.quick_pass(target, deadline: 1.second.ago)

    expect(created).to eq(0)
    expect(ActivityPubHttpClient).not_to have_received(:fetch_object).with('https://remote.example.com/notes/1/replies', any_args)
  end
end
