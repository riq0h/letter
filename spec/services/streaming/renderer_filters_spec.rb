# frozen_string_literal: true

require 'rails_helper'

# ストリーミングで配る投稿にもフィルタを当てる
RSpec.describe Streaming::Renderer do
  let(:user) { create(:actor) }
  let(:renderer) { described_class.new(user) }
  let(:friend) { create(:actor, :remote) }
  let(:status) { create(:activity_pub_object, :remote, actor: friend, content: '<p>A spoiler</p>') }

  def create_filter(action:, context:)
    Filter.create!(actor: user, title: 'Spoilers', context: context, filter_action: action)
          .filter_keywords.create!(keyword: 'spoiler', whole_word: false)
  end

  def add_to_home(status)
    HomeFeedEntry.create!(sort_id: status.id, object_id: status.id, actor_id: status.actor_id,
                          created_at: Time.current)
  end

  def public_subscription
    Streaming::Subscription.new('public', nil)
  end

  it 'reports the matching filter in a streamed post' do
    create_filter(action: 'warn', context: %w[home])
    add_to_home(status)

    payload = JSON.parse(renderer.home_item(status.id))

    expect(payload['filtered'].pluck('keyword_matches')).to eq([['spoiler']])
  end

  it 'does not stream a post hidden from the home timeline' do
    create_filter(action: 'hide', context: %w[home])
    add_to_home(status)

    expect(renderer.home_item(status.id)).to be_nil
    expect(renderer.home_status(status.id)).to be_nil
  end

  it 'streams a post to a timeline the hide filter does not cover' do
    create_filter(action: 'hide', context: %w[home])

    expect(renderer.timeline_status(public_subscription, status.id)).to be_present
  end

  it 'does not stream a post hidden from the public timelines' do
    create_filter(action: 'hide', context: %w[public])

    expect(renderer.timeline_status(public_subscription, status.id)).to be_nil
  end

  it 'does not stream a notification about a hidden post' do
    create_filter(action: 'hide', context: %w[notifications])
    notification = create(:notification, account: user, from_account: friend, notification_type: 'mention',
                                         activity_id: status.id.to_s)

    expect(renderer.notification(notification.id)).to be_nil
  end
end
