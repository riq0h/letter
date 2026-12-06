# frozen_string_literal: true

require 'rails_helper'

# 通知のアイコン。取り込んでいない相手のアバターは、プッシュ通知を送るジョブの中で、元のURLに届くかを確かめてから決める
RSpec.describe WebPushDelivery do
  include ActiveJob::TestHelper

  let(:recipient) { create(:actor, local: true, note: '') }
  let(:avatar_source) { 'https://media.remote.example/avatars/follower.png' }
  let(:follower) do
    create(:actor, :remote, note: '', raw_data: { 'icon' => { 'type' => 'Image', 'url' => avatar_source } }.to_json)
  end
  let(:store) { ActiveSupport::Cache::MemoryStore.new }

  before do
    allow(Rails).to receive(:cache).and_return(store)
    allow(ActorImageProcessor).to receive(:new).and_wrap_original do |original, *args|
      original.call(*args).tap { |processor| allow(processor).to receive(:validate_url_for_ssrf!).and_return(true) }
    end
  end

  def answer_head_with(code)
    allow(OutboundHttp).to receive(:request).and_return(instance_double(OutboundHttp::Response, code: code))
  end

  def subscribe(alerts: {}, **attrs)
    create(:web_push_subscription, :with_alerts, actor: recipient, **attrs).tap do |subscription|
      subscription.update!(alerts: subscription.alerts.merge(alerts)) if alerts.any?
    end
  end

  def push_jobs
    enqueued_jobs.select { |job| job['job_class'] == 'SendWebPushNotificationJob' }
  end

  # 積まれたプッシュ通知のジョブを実行し、送る内容に入ったアイコンを返す
  def sent_icons
    icons = []
    allow(described_class).to receive(:deliver_to_subscription) { |*args| icons << args.last[:icon] }
    perform_enqueued_jobs(only: SendWebPushNotificationJob)
    icons
  end

  context 'when the recipient has a subscription that takes the notification' do
    let!(:subscription) { subscribe }

    it 'does not ask the other server while the notification is being made' do
      answer_head_with(200)

      described_class.deliver_follow_notification(follower, recipient, 1)

      expect(OutboundHttp).not_to have_received(:request)
      expect(push_jobs.size).to eq(1)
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

    it 'sends with the default icon when the sender is gone by the time the job runs' do
      answer_head_with(200)
      described_class.deliver_follow_notification(follower, recipient, 1)
      follower.destroy!

      expect(sent_icons).to eq([nil])
      expect(OutboundHttp).not_to have_received(:request)
    end

    it 'uses the icon given to a job as it is, without asking the other server' do
      answer_head_with(404)
      SendWebPushNotificationJob.perform_later(subscription.id, 'follow', 'Title', 'Body',
                                               { notification_id: 1, icon: 'https://media.remote.example/queued.png' })

      expect(sent_icons).to eq(['https://media.remote.example/queued.png'])
      expect(OutboundHttp).not_to have_received(:request)
    end
  end

  context 'when no push will be sent' do
    it 'enqueues nothing when the alert for this type is off' do
      subscribe(alerts: { 'follow' => false })

      described_class.deliver_follow_notification(follower, recipient, 1)

      expect(push_jobs).to be_empty
    end
  end
end
