# frozen_string_literal: true

require 'rails_helper'

# ブロック・通知のミュート・ドメインブロックした相手からの通知は作らない(Mastodonの DropCondition と同じ)
RSpec.describe Notification do
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:sender) { create(:actor, :remote, domain: 'remote.example') }

  def notify
    described_class.safe_create!(account: owner, from_account: sender, notification_type: 'mention',
                                 activity_type: 'ActivityPubObject', activity_id: create(:activity_pub_object).id.to_s)
  end

  it 'notifies about an unrelated account' do
    expect(notify).to be_present
  end

  it 'drops notifications from a blocked account' do
    create(:block, actor: owner, target_actor: sender)

    expect(notify).to be_nil
    expect(described_class.count).to eq(0)
  end

  it 'drops notifications from an account muted with notifications' do
    create(:mute, actor: owner, target_actor: sender, notifications: true)

    expect(notify).to be_nil
  end

  it 'still notifies about an account muted without notifications' do
    create(:mute, actor: owner, target_actor: sender, notifications: false)

    expect(notify).to be_present
  end

  it 'drops notifications from a blocked domain' do
    create(:domain_block, actor: owner, domain: 'remote.example')

    expect(notify).to be_nil
  end

  it 'drops the end of a poll by a blocked account' do
    create(:block, actor: owner, target_actor: sender)
    question = create(:activity_pub_object, :remote, actor: sender, object_type: 'Question')
    poll = create(:poll, object: question)

    PollExpirationNotifyJob.new.send(:create_poll_notification, owner, poll)

    expect(described_class.where(account: owner, notification_type: 'poll')).to be_empty
  end

  it 'still notifies about a followed account on a blocked domain' do
    create(:domain_block, actor: owner, domain: 'remote.example')
    create(:follow, actor: owner, target_actor: sender, accepted: true)

    expect(notify).to be_present
  end
end
