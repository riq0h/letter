# frozen_string_literal: true

require 'rails_helper'

# 通知のアイコン。取り込んでいない相手のアバターは、プッシュ通知を実際に送るときに、元のURLに届くかを確かめてから決める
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

  # 積まれたプッシュ通知のジョブに渡ったアイコン
  def sent_icons
    enqueued_jobs.select { |job| job['job_class'] == 'SendWebPushNotificationJob' }
                 .map { |job| job['arguments'].last['icon'] }
  end

  context 'when the recipient has a subscription that takes the notification' do
    before { subscribe }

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

    it 'asks once even when several subscriptions take the notification' do
      subscribe(endpoint: 'https://push.example/send/second')
      answer_head_with(200)

      described_class.deliver_follow_notification(follower, recipient, 1)

      expect(sent_icons).to eq([avatar_source, avatar_source])
      expect(OutboundHttp).to have_received(:request).once
    end

    it 'still sends the notification when the check itself fails' do
      allow(store).to receive(:write).and_raise(StandardError, 'cache unavailable')
      answer_head_with(200)

      described_class.deliver_follow_notification(follower, recipient, 1)

      expect(sent_icons.size).to eq(1)
    end
  end

  context 'when no push will be sent' do
    before { answer_head_with(200) }

    it 'does not ask the other server when the recipient has no subscription' do
      described_class.deliver_follow_notification(follower, recipient, 1)

      expect(OutboundHttp).not_to have_received(:request)
      expect(SendWebPushNotificationJob).not_to have_been_enqueued
    end

    it 'does not ask the other server when the alert for this type is off' do
      subscribe(alerts: { 'follow' => false })

      described_class.deliver_follow_notification(follower, recipient, 1)

      expect(OutboundHttp).not_to have_received(:request)
      expect(SendWebPushNotificationJob).not_to have_been_enqueued
    end
  end

  describe 'the order of the streaming event and the push' do
    it 'publishes the notification to streaming before the push asks about the avatar' do
      subscribe
      events = []
      allow(StreamingEvent).to receive(:publish_notification) { events << :streaming }
      allow(OutboundHttp).to receive(:request) do
        events << :avatar_check
        instance_double(OutboundHttp::Response, code: 200)
      end

      Notification.create!(account: recipient, from_account: follower, activity_type: 'Follow',
                           activity_id: '1', notification_type: 'follow')

      expect(events).to eq(%i[streaming avatar_check])
    end
  end
end
