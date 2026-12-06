# frozen_string_literal: true

require 'rails_helper'

# 通知は、指している投稿・フォロー・お気に入り・ブーストと一緒に消える(Mastodonと同じ)。
# 既読位置(マーカー)がその通知なら、前の通知に移す
RSpec.describe Notification do
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:remote) { create(:actor, :remote) }
  let(:status) { create(:activity_pub_object, actor: owner) }

  it 'goes away with the status it is about' do
    Favourite.create!(actor: remote, object: status)
    mention_post = create(:activity_pub_object, :remote, actor: remote)
    described_class.create!(account: owner, from_account: remote, notification_type: 'mention',
                            activity_type: 'ActivityPubObject', activity_id: mention_post.id)
    expect(owner.notifications.count).to eq(2)

    status.destroy!
    mention_post.destroy!

    expect(owner.notifications.count).to eq(0)
  end

  it 'goes away when the favourite or the boost is undone' do
    favourite = Favourite.create!(actor: remote, object: status)
    reblog = Reblog.create!(actor: remote, object: status)
    other_favourite = Favourite.create!(actor: create(:actor, :remote), object: status)
    expect(owner.notifications.pluck(:notification_type)).to contain_exactly('favourite', 'reblog', 'favourite')

    favourite.destroy!
    reblog.destroy!

    expect(owner.notifications.pluck(:from_account_id)).to eq([other_favourite.actor_id])
  end

  it 'goes away with the follow and the follow request' do
    follow = create(:follow, :accepted, actor: remote, target_actor: owner)
    described_class.create_follow_notification(follow)
    request = create(:follow, actor: create(:actor, :remote), target_actor: owner)
    described_class.create_follow_request_notification(request)

    follow.destroy!
    request.destroy!

    expect(owner.notifications.count).to eq(0)
  end

  it 'moves the read position to the previous notification' do
    older = described_class.create_follow_notification(create(:follow, :accepted, actor: create(:actor, :remote), target_actor: owner))
    favourite = Favourite.create!(actor: remote, object: status)
    marker = Marker.create!(actor: owner, timeline: 'notifications',
                            last_read_id: owner.notifications.find_by!(notification_type: 'favourite').id.to_s)

    favourite.destroy!

    expect(marker.reload.last_read_id).to eq(older.id.to_s)
  end
end
