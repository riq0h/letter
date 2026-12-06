# frozen_string_literal: true

require 'rails_helper'

# 知っているすべてのサーバからの絵文字の発見は、少しずつ、並行せずに進める
RSpec.describe RemoteEmojiDiscoveryJob do
  include ActiveJob::TestHelper

  let(:service) { instance_double(RemoteEmojiDiscoveryService, discover_from_domain: 0) }
  let(:asked) { [] }

  def remote_actor(domain)
    create(:actor, :remote, domain: domain)
  end

  before do
    stub_const('RemoteEmojiDiscoveryJob::DOMAINS_PER_JOB', 2)
    allow(RemoteEmojiDiscoveryService).to receive(:new).and_return(service)
    allow(service).to receive(:discover_from_domain) do |domain, **|
      asked << domain
      0
    end
    create(:actor, local: true)
  end

  it 'asks only the given server when a domain is given' do
    remote_actor('a.example')

    described_class.perform_now('b.example')

    expect(asked).to eq(['b.example'])
    expect(described_class).not_to have_been_enqueued
  end

  it 'asks a few servers and hands the rest to the next job' do
    %w[c.example a.example b.example a.example].each { |domain| remote_actor(domain) }

    described_class.perform_now

    expect(asked).to eq(%w[a.example b.example])
    expect(described_class).to have_been_enqueued.with(nil, after: 'b.example', created: 0).once
  end

  it 'visits every server once and then stops' do
    %w[a.example b.example c.example d.example e.example].each { |domain| remote_actor(domain) }

    perform_enqueued_jobs { described_class.perform_later }

    expect(asked).to eq(%w[a.example b.example c.example d.example e.example])
    expect(described_class).not_to have_been_enqueued
  end

  it 'skips blocked servers and servers that stopped answering' do
    %w[a.example blocked.example dead.example d.example].each { |domain| remote_actor(domain) }
    create(:domain_block, actor: Actor.find_by(local: true), domain: 'blocked.example')
    create(:unavailable_server, domain: 'dead.example', first_error_at: 30.days.ago, last_error_at: 1.day.ago)

    described_class.perform_now

    expect(asked).to eq(%w[a.example d.example])
  end

  it 'stops the sweep once enough new emojis were recorded' do
    stub_const('RemoteEmojiDiscoveryJob::SWEEP_MAX_NEW_EMOJIS', 5)
    %w[a.example b.example c.example d.example].each { |domain| remote_actor(domain) }
    limits = []
    allow(service).to receive(:discover_from_domain) do |domain, limit:|
      asked << domain
      limits << limit
      3
    end

    perform_enqueued_jobs { described_class.perform_later }

    expect(asked).to eq(%w[a.example b.example])
    expect(limits).to eq([5, 2])
  end

  it 'reads a bounded number of emojis from each server of a sweep' do
    remote_actor('a.example')

    described_class.perform_now

    expect(service).to have_received(:discover_from_domain)
      .with('a.example', limit: described_class::SWEEP_EMOJIS_PER_DOMAIN)
  end

  describe '.start_sweep' do
    before { allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new) }

    it 'starts one sweep and refuses another while it runs' do
      remote_actor('a.example')
      remote_actor('b.example')
      remote_actor('c.example')

      expect(described_class.start_sweep).to be_present
      expect(described_class.start_sweep).to be_nil
      expect(described_class).to have_been_enqueued.once
    end

    it 'accepts a new sweep after the previous one finished' do
      remote_actor('a.example')

      expect(described_class.start_sweep).to be_present
      perform_enqueued_jobs
      expect(described_class.start_sweep).to be_present
    end
  end
end
