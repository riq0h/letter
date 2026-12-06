# frozen_string_literal: true

require 'rails_helper'

# リストの返信の設定(replies_policy)・ブースト・排他のリスト(exclusive)
# (MastodonのFeedManager#filter_from_list?・filter_from_homeと同じ)
RSpec.describe TimelineQuery do
  let(:user) { create(:actor) }
  let(:member) { create(:actor, :remote) }
  let(:other_member) { create(:actor, :remote) }
  let(:followed) { create(:actor, :remote) }
  let(:stranger) { create(:actor, :remote) }

  def post_by(actor, reply_to: nil, visibility: 'public')
    create(:activity_pub_object, :note, actor: actor, visibility: visibility, in_reply_to_ap_id: reply_to&.ap_id)
  end

  def list_with(*members, **attributes)
    create(:list, actor: user, **attributes).tap do |list|
      members.each { |actor| create(:list_membership, list: list, actor: actor) }
    end
  end

  def list_timeline(list, params = {})
    described_class.new(user, { limit: 20 }.merge(params)).build_list_timeline(list)
  end

  def home(params = {})
    described_class.new(user, { limit: 20 }.merge(params)).build_home_timeline
  end

  before { create(:follow, :accepted, actor: user, target_actor: followed) }

  describe 'replies in a list' do
    let!(:replies) do
      {
        to_member: post_by(member, reply_to: post_by(other_member)),
        to_followed: post_by(member, reply_to: post_by(followed)),
        to_user: post_by(member, reply_to: post_by(user)),
        to_self: post_by(member, reply_to: post_by(member)),
        to_stranger: post_by(member, reply_to: post_by(stranger)),
        to_unknown: create(:activity_pub_object, :note, actor: member, in_reply_to_ap_id: 'https://remote.example.com/statuses/gone')
      }
    end

    def replies_in(list)
      list_timeline(list).select(&:reply?).map { |status| replies.key(status) }
    end

    it 'shows replies to the members of the list with the list policy' do
      expect(replies_in(list_with(member, other_member, replies_policy: 'list'))).to contain_exactly(:to_member, :to_user, :to_self)
    end

    it 'shows replies to followed accounts with the followed policy' do
      expect(replies_in(list_with(member, other_member, replies_policy: 'followed'))).to contain_exactly(:to_followed, :to_user, :to_self)
    end

    it 'shows only replies to the user and the thread of the author with the none policy' do
      expect(replies_in(list_with(member, other_member, replies_policy: 'none'))).to contain_exactly(:to_user, :to_self)
    end

    it 'leaves out replies to posts this server does not have' do
      expect(replies_in(list_with(member, replies_policy: 'followed'))).not_to include(:to_unknown)
    end
  end

  describe 'boosts in a list' do
    let(:list) { list_with(member, other_member) }

    it 'shows boosts by the members' do
      boosted = post_by(stranger)
      reblog = create(:reblog, actor: member, object: boosted)

      expect(list_timeline(list)).to eq([reblog])
    end

    it 'leaves out boosts of followers-only posts and of accounts the user blocked' do
      create(:block, actor: user, target_actor: stranger)
      create(:reblog, actor: member, object: post_by(stranger))
      create(:reblog, actor: member, object: post_by(followed, visibility: 'private'))

      expect(list_timeline(list)).to eq([])
    end

    it 'leaves out boosts by members the user muted' do
      create(:mute, actor: user, target_actor: member)
      create(:reblog, actor: member, object: post_by(stranger))

      expect(list_timeline(list)).to eq([])
    end

    it 'shows a post once, where it first appeared' do
      own_post = post_by(member)
      create(:reblog, actor: other_member, object: own_post)
      boosted = post_by(stranger)
      first_boost = create(:reblog, actor: member, object: boosted)
      create(:reblog, actor: other_member, object: boosted)

      expect(list_timeline(list)).to eq([first_boost, own_post])
    end

    it 'pages through posts and boosts in order' do
      older = post_by(member)
      reblog = create(:reblog, actor: other_member, object: post_by(stranger))
      newer = post_by(member)

      first_page = list_timeline(list, limit: 2)
      expect(first_page).to eq([newer, reblog])
      expect(list_timeline(list, limit: 2, max_id: reblog.timeline_id)).to eq([older])
    end

    it 'returns the posts and boosts right after min_id, newest first' do
      oldest = post_by(member)
      older = post_by(member)
      reblog = create(:reblog, actor: other_member, object: post_by(stranger))
      post_by(member)

      expect(list_timeline(list, limit: 2, min_id: oldest.id)).to eq([reblog, older])
    end

    it 'leaves out boosts by members whose boosts the user chose not to see' do
      create(:follow, :accepted, actor: user, target_actor: member, show_reblogs: false)
      create(:reblog, actor: member, object: post_by(stranger))
      shown = create(:reblog, actor: other_member, object: post_by(stranger))

      expect(list_timeline(list)).to eq([shown])
    end
  end

  describe 'exclusive lists' do
    let!(:followed_post) { post_by(followed) }
    let!(:followed_boost) { create(:reblog, actor: followed, object: post_by(stranger)) }
    let!(:own_post) { post_by(user) }

    it 'keeps the posts and boosts of its members out of the home timeline' do
      list_with(followed, user, exclusive: true)

      expect(home).to eq([own_post])
    end

    it 'keeps them out of the home timeline built from the feed as well' do
      list_with(followed, exclusive: true)
      [followed_post, own_post].each { |status| HomeFeedManager.add_status(status) }
      HomeFeedManager.add_reblog(followed_boost)

      expect(home).to eq([own_post])
    end

    it 'leaves the home timeline alone for lists that are not exclusive' do
      list_with(followed)

      expect(home).to contain_exactly(followed_post, followed_boost, own_post)
    end

    it 'still shows the members in the list' do
      list = list_with(followed, exclusive: true)

      expect(list_timeline(list)).to contain_exactly(followed_post, followed_boost)
    end
  end
end
