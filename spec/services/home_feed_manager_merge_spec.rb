# frozen_string_literal: true

require 'rails_helper'

# フォローが成立したら、相手の最近の投稿とブーストをホームに入れる(Mastodonの MergeWorker と同じ)
RSpec.describe HomeFeedManager do
  include ActiveJob::TestHelper

  let!(:user) { create(:actor, local: true) }
  let(:friend) { create(:actor, :remote) }
  let!(:own_post) { create(:activity_pub_object, :note, actor: user, local: true) }

  before { described_class.add_status(own_post) }

  def friend_post(visibility: 'public')
    create(:activity_pub_object, :note, actor: friend, visibility: visibility)
  end

  it 'adds the recent posts and boosts of an account when following it is accepted' do
    post = friend_post
    boost = Reblog.create!(actor: friend, object: create(:activity_pub_object, :note, actor: create(:actor, :remote)))
    follow = create(:follow, actor: user, target_actor: friend, accepted: false)

    expect { perform_enqueued_jobs(only: MergeHomeFeedJob) { follow.accept! } }
      .to change { HomeFeedEntry.where(actor_id: friend.id).count }.from(0).to(2)
    expect(HomeFeedEntry.where(object_id: post.id.to_s)).to exist
    expect(HomeFeedEntry.where(reblog_id: boost.id)).to exist
  end

  it 'does the same for a follow that is accepted from the start' do
    friend_post

    expect { perform_enqueued_jobs(only: MergeHomeFeedJob) { create(:follow, :accepted, actor: user, target_actor: friend) } }
      .to change { HomeFeedEntry.where(actor_id: friend.id).count }.by(1)
  end

  it 'brings the posts back after unfollowing and following again' do
    post = friend_post
    follow = create(:follow, :accepted, actor: user, target_actor: friend)
    described_class.add_status(post)
    follow.unfollow!
    expect(HomeFeedEntry.where(object_id: post.id.to_s)).not_to exist

    perform_enqueued_jobs(only: MergeHomeFeedJob) { create(:follow, :accepted, actor: user, target_actor: friend) }

    expect(HomeFeedEntry.where(object_id: post.id.to_s)).to exist
  end

  it 'leaves out direct messages' do
    dm = friend_post(visibility: 'direct')
    create(:follow, :accepted, actor: user, target_actor: friend)

    described_class.merge_actor(friend.id)

    expect(HomeFeedEntry.where(object_id: dm.id.to_s)).not_to exist
  end

  it 'leaves out posts older than the oldest entry once the home timeline holds MERGE_LIMIT entries' do
    stub_const('HomeFeedManager::MERGE_LIMIT', 1)
    old_post = friend_post.tap { |status| status.update_column(:id, (own_post.id.to_i - 1_000).to_s) }
    create(:follow, :accepted, actor: user, target_actor: friend)

    described_class.merge_actor(friend.id)

    expect(HomeFeedEntry.where(object_id: old_post.id.to_s)).not_to exist
  end

  it 'also adds older posts while the home timeline holds fewer than MERGE_LIMIT entries' do
    old_post = friend_post.tap { |status| status.update_column(:id, (own_post.id.to_i - 1_000).to_s) }
    create(:follow, :accepted, actor: user, target_actor: friend)

    described_class.merge_actor(friend.id)

    expect(HomeFeedEntry.where(object_id: old_post.id.to_s)).to exist
  end

  it 'adds at most MERGE_LIMIT posts and boosts in total, keeping the newest' do
    stub_const('HomeFeedManager::MERGE_LIMIT', 3)
    base = 1.minute.from_now.change(usec: 0)
    older_post, newer_post = [1, 3].map do |minutes|
      friend_post.tap { |status| status.update_column(:id, Letter::Snowflake.generate_at(base + minutes.minutes, sequence: 0)) }
    end
    boosts = [2, 4].map do |minutes|
      Reblog.create!(actor: friend, object: create(:activity_pub_object, :note, actor: create(:actor, :remote)))
            .tap { |reblog| reblog.update_column(:created_at, base + minutes.minutes) }
    end
    create(:follow, :accepted, actor: user, target_actor: friend)

    described_class.merge_actor(friend.id)

    expect(HomeFeedEntry.where(actor_id: friend.id).pluck(:object_id))
      .to contain_exactly(newer_post.id.to_s, *boosts.map { |reblog| reblog.object_id.to_s })
    expect(HomeFeedEntry.where(object_id: older_post.id.to_s)).not_to exist
  end

  it 'does nothing when the home timeline has not been built yet' do
    HomeFeedEntry.delete_all
    friend_post
    create(:follow, :accepted, actor: user, target_actor: friend)

    described_class.merge_actor(friend.id)

    expect(HomeFeedEntry.count).to eq(0)
  end

  it 'does not add the posts of an account that is not followed' do
    friend_post

    described_class.merge_actor(friend.id)

    expect(HomeFeedEntry.where(actor_id: friend.id)).not_to exist
  end
end
