# frozen_string_literal: true

require 'rails_helper'

# 通知の受け取りの方針が、どの送り主のどの通知に当たるか(Mastodonの NotifyService の DropCondition・FilterCondition と同じ)
RSpec.describe Notification do
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:sender) { create(:actor, :remote) }

  def policy(values)
    NotificationPolicy.of(owner).update!(values)
  end

  def follow!(from, to, at: Time.current)
    create(:follow, :accepted, actor: from, target_actor: to, created_at: at)
  end

  # 通知を作り、受け取った(:accept)・絞り込んだ(:filter)・作らなかった(:drop)を返す
  def outcome(type: 'mention', from: sender, status: create(:activity_pub_object, :remote, actor: from))
    notification = described_class.safe_create!(account: owner, from_account: from, notification_type: type,
                                                activity_type: 'ActivityPubObject', activity_id: status.id.to_s)
    return :drop if notification.nil?

    notification.filtered? ? :filter : :accept
  end

  def remote_account(published: nil, first_seen: Time.current, **attributes)
    raw_data = { 'type' => 'Person', 'published' => published&.iso8601 }.compact.to_json
    create(:actor, :remote, raw_data: raw_data, created_at: first_seen, **attributes)
  end

  it 'accepts everything while no policy is saved' do
    expect(outcome).to eq(:accept)
    expect(outcome(from: remote_account(published: 1.day.ago, actor_type: 'Service'))).to eq(:accept)
  end

  describe 'accounts that do not follow the owner' do
    before { policy(for_not_followers: 'filter') }

    it 'filters an account that does not follow, and one that started following in the last three days' do
      recent = create(:actor, :remote)
      follow!(recent, owner, at: 1.day.ago)

      expect(outcome).to eq(:filter)
      expect(outcome(from: recent)).to eq(:filter)
    end

    it 'accepts an account that has followed for longer' do
      follow!(sender, owner, at: 10.days.ago)

      expect(outcome).to eq(:accept)
    end
  end

  describe 'new accounts' do
    before { policy(for_new_accounts: 'filter') }

    it 'goes by the date the account says it was made on' do
      expect(outcome(from: remote_account(published: 5.days.ago, first_seen: 5.days.ago))).to eq(:filter)
      expect(outcome(from: remote_account(published: 2.years.ago, first_seen: Time.current))).to eq(:accept)
    end

    it 'goes by the day this server first saw the account when it gives no date' do
      expect(outcome(from: remote_account(first_seen: Time.current))).to eq(:filter)
      expect(outcome(from: remote_account(first_seen: 2.months.ago))).to eq(:accept)
    end

    it 'accepts a new account the owner follows' do
      newcomer = remote_account(published: 5.days.ago)
      follow!(owner, newcomer)

      expect(outcome(from: newcomer)).to eq(:accept)
    end
  end

  describe 'private mentions' do
    before { policy(for_private_mentions: 'filter') }

    def direct_message(from: sender, in_reply_to: nil)
      create(:activity_pub_object, :remote, :direct, actor: from, in_reply_to_ap_id: in_reply_to&.ap_id)
    end

    it 'filters a private mention from an account the owner does not follow, but not a public one' do
      expect(outcome(status: direct_message)).to eq(:filter)
      expect(outcome).to eq(:accept)
    end

    it 'accepts a private mention from an account the owner follows' do
      follow!(owner, sender)

      expect(outcome(status: direct_message)).to eq(:accept)
    end

    it 'accepts a private reply in a thread where the owner privately mentioned the sender' do
      opening = create(:activity_pub_object, :direct, actor: owner)
      Mention.create!(object: opening, actor: sender, ap_id: "#{opening.ap_id}#mention-#{sender.id}")
      reply = direct_message(in_reply_to: opening)
      follow_up = direct_message(in_reply_to: reply)

      expect(outcome(status: reply)).to eq(:accept)
      expect(outcome(status: follow_up)).to eq(:accept)
    end

    it 'filters a private reply to a post in which the owner did not mention the sender' do
      opening = create(:activity_pub_object, :direct, actor: owner)

      expect(outcome(status: direct_message(in_reply_to: opening))).to eq(:filter)
    end
  end

  describe 'bots' do
    before { policy(for_bots: 'filter') }

    it 'filters an automated account, unless the owner follows it' do
      followed_bot = create(:actor, :remote, actor_type: 'Application')
      follow!(owner, followed_bot)

      expect(outcome(from: create(:actor, :remote, actor_type: 'Service'))).to eq(:filter)
      expect(outcome(from: followed_bot)).to eq(:accept)
      expect(outcome).to eq(:accept)
    end
  end

  it 'drops a notification when one matching policy drops and another filters' do
    policy(for_not_following: 'filter', for_new_accounts: 'drop')

    expect(outcome(from: remote_account(published: 1.day.ago))).to eq(:drop)
    expect(outcome(from: remote_account(published: 1.year.ago))).to eq(:filter)
  end

  it 'applies the policy to interactions, but not to posts, edits and polls the owner asked for' do
    policy(for_not_following: 'drop')

    expect(%w[mention favourite reblog quote].map { |type| outcome(type: type) }).to all(eq(:drop))
    expect(%w[status update quoted_update poll].map { |type| outcome(type: type) }).to all(eq(:accept))
    expect(described_class.create_follow_notification(follow!(sender, owner))).to be_nil
  end

  it 'applies the policy to being added to a collection, but not to edits of a collection the owner is in' do
    policy(for_not_following: 'drop')

    expect(outcome(type: 'added_to_collection')).to eq(:drop)
    expect(outcome(type: 'collection_update')).to eq(:accept)
  end

  it 'has nobody to apply the policy for limited accounts to' do
    policy(for_limited_accounts: 'drop')

    expect(outcome).to eq(:accept)
  end

  it 'accepts everything from a sender whose request was accepted' do
    policy(for_not_following: 'drop', for_not_followers: 'filter')
    NotificationPermission.grant!(owner, sender)

    expect(outcome).to eq(:accept)
  end
end
