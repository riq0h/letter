# frozen_string_literal: true

require 'rails_helper'

# このサーバのアカウントの投稿数は、DMを除いた投稿とブーストを数える(Mastodonの Status#increment_counter_caches と同じ)
RSpec.describe Actor do
  let(:owner) { create(:actor, username: 'owner', local: true) }

  it 'does not count direct messages' do
    create(:activity_pub_object, actor: owner, visibility: 'public')
    create(:activity_pub_object, actor: owner, visibility: 'private')
    create(:activity_pub_object, actor: owner, visibility: 'direct')

    expect(owner.reload.posts_count).to eq(2)
  end

  it 'counts posts with a poll' do
    create(:activity_pub_object, actor: owner, object_type: 'Question')

    expect(owner.reload.posts_count).to eq(1)
  end

  it 'counts boosts and stops counting them when they are undone' do
    remote_post = create(:activity_pub_object, :remote, actor: create(:actor, :remote))

    reblog = Reblog.create!(actor: owner, object: remote_post)
    expect(owner.reload.posts_count).to eq(1)

    reblog.destroy!
    expect(owner.reload.posts_count).to eq(0)
  end

  it 'goes down when a post is deleted' do
    status = create(:activity_pub_object, actor: owner)
    expect(owner.reload.posts_count).to eq(1)

    status.destroy!

    expect(owner.reload.posts_count).to eq(0)
  end
end
