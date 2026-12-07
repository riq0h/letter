# frozen_string_literal: true

require 'rails_helper'

# 他サーバの投稿がメンションしている、まだ知らないアカウントを取りに行ってメンションを記録する
# (MastodonのMentionResolveWorkerと同じ)
RSpec.describe ResolveMentionJob do
  let(:author) { create(:actor, :remote, domain: 'remote.example', ap_id: 'https://remote.example/users/alice') }
  let(:status) { create(:activity_pub_object, :remote, actor: author, ap_id: 'https://remote.example/notes/1') }
  let(:carol_uri) { 'https://far.example/users/carol' }
  let(:fetcher) { instance_double(ActorFetcher) }

  before { allow(ActorFetcher).to receive(:new).and_return(fetcher) }

  it 'fetches the account and records the mention, without a notification' do
    allow(fetcher).to receive(:fetch_and_create).with(carol_uri, temporary_failure: true) do
      create(:actor, :remote, username: 'carol', domain: 'far.example', ap_id: carol_uri)
    end

    described_class.perform_now(status.id, carol_uri)

    expect(status.mentioned_actors.map(&:ap_id)).to eq([carol_uri])
    expect(Notification.count).to eq(0)
  end

  it 'does nothing when the account cannot be fetched' do
    allow(fetcher).to receive(:fetch_and_create).and_return(nil)

    described_class.perform_now(status.id, carol_uri)

    expect(status.mentions).to be_empty
  end

  it 'uses an account that became known in the meantime without fetching it' do
    carol = create(:actor, :remote, domain: 'far.example', ap_id: carol_uri)
    allow(fetcher).to receive(:fetch_and_create)

    described_class.perform_now(status.id, carol_uri)
    described_class.perform_now(status.id, carol_uri)

    expect(status.mentioned_actors).to eq([carol])
    expect(fetcher).not_to have_received(:fetch_and_create)
  end

  it 'fetches accounts on the same server one at a time' do
    same_host = [described_class.new(status.id, carol_uri), described_class.new('1', 'https://far.example/users/dave')]
    other_host = described_class.new(status.id, 'https://near.example/users/erin')

    expect(same_host.map(&:concurrency_key).uniq).to eq(['ResolveMentionJob/far.example'])
    expect(other_host.concurrency_key).to eq('ResolveMentionJob/near.example')
    expect(described_class.concurrency_limit).to eq(1)
  end

  it 'does nothing when the post is gone' do
    allow(fetcher).to receive(:fetch_and_create)
    status_id = status.id
    status.destroy!

    described_class.perform_now(status_id, carol_uri)

    expect(fetcher).not_to have_received(:fetch_and_create)
    expect(Mention.count).to eq(0)
  end
end
