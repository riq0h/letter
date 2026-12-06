# frozen_string_literal: true

require 'rails_helper'

# 通知のアイコン。取り込んでいない相手のアバターは、通知を作るときに元のURLに届くかを確かめてから決める
RSpec.describe WebPushDelivery do
  include ActiveJob::TestHelper

  let(:recipient) { create(:actor, local: true, note: '') }
  let(:avatar_source) { 'https://media.remote.example/avatars/follower.png' }
  let(:follower) do
    create(:actor, :remote, note: '', raw_data: { 'icon' => { 'type' => 'Image', 'url' => avatar_source } }.to_json)
  end
  let(:store) { ActiveSupport::Cache::MemoryStore.new }
  let(:sent_icons) { [] }

  before do
    allow(Rails).to receive(:cache).and_return(store)
    allow(ActorImageProcessor).to receive(:new).and_wrap_original do |original, *args|
      original.call(*args).tap { |processor| allow(processor).to receive(:validate_url_for_ssrf!).and_return(true) }
    end
    allow(described_class).to receive(:deliver_to_actor) { |*args| sent_icons << args.last[:icon] }
  end

  def answer_head_with(code)
    allow(OutboundHttp).to receive(:request).and_return(instance_double(OutboundHttp::Response, code: code))
  end

  it 'uses the fallback icon when the avatar has never been checked and its URL is dead' do
    answer_head_with(404)

    described_class.deliver_follow_notification(follower, recipient, 1)

    expect(sent_icons).to contain_exactly(end_with('/icon.png'))
    expect(RefreshRemoteActorJob).to have_been_enqueued.with(follower.id)
  end

  it 'uses the remote URL when it is reachable, and does not ask again for the next notification' do
    answer_head_with(200)

    2.times { |i| described_class.deliver_follow_notification(follower, recipient, i + 1) }

    expect(sent_icons).to eq([avatar_source, avatar_source])
    expect(OutboundHttp).to have_received(:request).once
    expect(PrefetchRemoteAvatarJob).not_to have_been_enqueued
  end

  it 'still sends the notification when the check itself fails' do
    allow(store).to receive(:write).and_raise(StandardError, 'cache unavailable')
    answer_head_with(200)

    described_class.deliver_follow_notification(follower, recipient, 1)

    expect(sent_icons.size).to eq(1)
  end
end
