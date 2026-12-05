# frozen_string_literal: true

require 'rails_helper'

# フォローをやめた相手の投稿や、消した投稿・ブーストを、ホームのエントリから外す
RSpec.describe HomeFeedManager do
  let!(:user) { create(:actor, local: true) }
  let(:friend) { create(:actor, :remote) }
  let!(:follow) { create(:follow, :accepted, actor: user, target_actor: friend) }
  let!(:friend_post) { create(:activity_pub_object, :note, actor: friend) }
  let!(:friend_boost) { Reblog.create!(actor: friend, object: create(:activity_pub_object, :note, actor: create(:actor, :remote))) }
  let!(:own_post) { create(:activity_pub_object, :note, actor: user, local: true) }

  before do
    described_class.add_status(friend_post)
    described_class.add_reblog(friend_boost)
    described_class.add_status(own_post)
  end

  def entry_object_ids
    HomeFeedEntry.pluck(:object_id)
  end

  describe 'unfollowing' do
    it "removes the account's posts and boosts" do
      follow.unfollow!

      expect(HomeFeedEntry.where(actor_id: friend.id)).to be_empty
      expect(entry_object_ids).to eq([own_post.id.to_s])
    end

    it 'removes them when the follow ends because the other server rejected it' do
      follow.destroy!

      expect(HomeFeedEntry.where(actor_id: friend.id)).to be_empty
    end

    it 'removes them when the account is blocked' do
      create(:block, actor: user, target_actor: friend)
      user.follows.find_by(target_actor: friend).destroy

      expect(HomeFeedEntry.where(actor_id: friend.id)).to be_empty
    end

    it 'keeps them when the follow is moved to a new account' do
      follow.keep_home_feed = true
      follow.unfollow!

      expect(HomeFeedEntry.where(actor_id: friend.id).count).to eq(2)
    end

    it 'keeps them when a follow request that was never accepted is withdrawn' do
      pending_target = create(:actor, :remote)
      # フォロー中のタグに合って入った投稿
      tagged = create(:activity_pub_object, :note, actor: pending_target, visibility: 'public')
      HomeFeedEntry.insert({ sort_id: tagged.id.to_s, object_id: tagged.id.to_s, reblog_id: nil,
                             actor_id: pending_target.id, created_at: Time.current })

      create(:follow, actor: user, target_actor: pending_target, accepted: false).destroy!

      expect(HomeFeedEntry.where(object_id: tagged.id.to_s)).to exist
    end

    it 'keeps the own posts when a follower from another server stops following' do
      create(:follow, :accepted, actor: friend, target_actor: user).destroy!

      expect(entry_object_ids).to include(own_post.id.to_s)
    end
  end

  describe 'deleting' do
    it 'removes an own post that was deleted, together with its boosts' do
      described_class.add_reblog(Reblog.create!(actor: friend, object: own_post))

      own_post.destroy

      expect(HomeFeedEntry.where(object_id: own_post.id.to_s)).to be_empty
    end

    it 'removes a post of another server that was deleted' do
      friend_post.destroy

      expect(HomeFeedEntry.where(object_id: friend_post.id.to_s)).to be_empty
    end

    it 'removes an own boost that was undone' do
      own_boost = Reblog.create!(actor: user, object: create(:activity_pub_object, :note, actor: friend))
      described_class.add_reblog(own_boost)

      own_boost.destroy

      expect(HomeFeedEntry.where(reblog_id: own_boost.id)).to be_empty
    end
  end
end
