# frozen_string_literal: true

require 'rails_helper'

# 他サーバのアカウントの数は、相手のサーバから読んだ値を保ち、こちらの記録からは数え直さない
RSpec.describe Actor do
  include ActiveJob::TestHelper

  let(:user) { create(:actor) }
  let(:remote) { create(:actor, :remote, posts_count: 1200, following_count: 340, followers_count: 5600) }

  # このサーバのアカウントの数え直しのジョブだけを、その場で動かす
  def recount(&)
    perform_enqueued_jobs(only: UpdateFollowerCountsJob, &)
  end

  describe 'following a remote account' do
    it 'adds one to its followers instead of recounting local records' do
      recount { create(:follow, :accepted, actor: user, target_actor: remote) }

      expect(remote.reload.followers_count).to eq(5601)
      expect(remote.following_count).to eq(340)
      expect(user.reload.following_count).to eq(1)
    end

    it 'adds one only when a pending follow is accepted' do
      follow = recount { create(:follow, actor: user, target_actor: remote, accepted: false) }
      expect(remote.reload.followers_count).to eq(5600)

      recount { follow.update!(accepted: true, accepted_at: Time.current) }

      expect(remote.reload.followers_count).to eq(5601)
    end

    it 'takes one off when the follow is removed' do
      follow = recount { create(:follow, :accepted, actor: user, target_actor: remote) }

      recount { follow.destroy! }

      expect(remote.reload.followers_count).to eq(5600)
      expect(user.reload.following_count).to eq(0)
    end
  end

  describe 'being followed by a remote account' do
    it 'adds one to its following and recounts the local followers' do
      recount { create(:follow, :accepted, actor: remote, target_actor: user) }

      expect(remote.reload.following_count).to eq(341)
      expect(remote.followers_count).to eq(5600)
      expect(user.reload.followers_count).to eq(1)
    end
  end

  describe 'recounting' do
    it 'leaves the numbers of a remote account alone' do
      remote.update_following_count!
      remote.update_followers_count!
      remote.update_posts_count!

      expect(remote.reload).to have_attributes(posts_count: 1200, following_count: 340, followers_count: 5600)
    end

    it 'never lets an adjusted number go below zero' do
      remote.update_columns(followers_count: 0)

      remote.adjust_remote_count!(:followers_count, -1)

      expect(remote.reload.followers_count).to eq(0)
    end

    it 'does not adjust a local account or an unknown column' do
      user.adjust_remote_count!(:followers_count, 1)

      expect(user.reload.followers_count).to eq(0)
      expect { remote.adjust_remote_count!(:id, 1) }.to raise_error(ArgumentError)
    end
  end

  describe 'posts of a remote account' do
    it 'adds one for a received post and takes one off when it is deleted' do
      note = create(:activity_pub_object, :note, :remote, actor: remote, visibility: 'public')
      expect(remote.reload.posts_count).to eq(1201)

      note.destroy!

      expect(remote.reload.posts_count).to eq(1200)
    end

    it 'counts a received poll as a post' do
      poll = create(:activity_pub_object, :question, :remote, actor: remote, visibility: 'public')
      expect(remote.reload.posts_count).to eq(1201)

      poll.destroy!

      expect(remote.reload.posts_count).to eq(1200)
    end

    it 'does not count direct messages or posts stored only as pins' do
      create(:activity_pub_object, :note, :remote, actor: remote, visibility: 'direct')
      create(:activity_pub_object, :note, :remote, actor: remote, visibility: 'public', is_pinned_only: true)

      expect(remote.reload.posts_count).to eq(1200)
    end

    it 'keeps the number when a Create activity of the account is processed' do
      note = create(:activity_pub_object, :note, :remote, actor: remote, visibility: 'public')
      activity = create(:activity, actor: remote, activity_type: 'Create', object_ap_id: note.ap_id, local: false)

      ActivityProcessor.new(activity).process!

      expect(remote.reload.posts_count).to eq(1201)
    end
  end
end
