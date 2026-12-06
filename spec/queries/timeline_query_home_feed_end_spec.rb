# frozen_string_literal: true

require 'rails_helper'

# ホームのフィードは新しい側の一定件数だけを持つ。古い方へ読み進めてフィードが尽きたら、続きをデータベースから読む
RSpec.describe TimelineQuery do
  let!(:user) { create(:actor, local: true) }
  let(:friend) { create(:actor, :remote) }

  def note(minutes_ago)
    create(:activity_pub_object, :remote, :note, actor: friend, id: Letter::Snowflake.generate_at(minutes_ago.minutes.ago, sequence: 0))
  end

  def home(params = {})
    described_class.new(user, params.merge(limit: 4)).build_home_timeline.map(&:id)
  end

  before { create(:follow, actor: user, target_actor: friend, accepted: true) }

  it 'continues with older posts that are no longer in the feed' do
    posts = [50, 40, 30, 20, 10].map { |minutes| note(minutes) }
    HomeFeedEntry.delete_all
    posts.last(2).each { |post| HomeFeedManager.add_status(post) }

    expect(home).to eq(posts.last(4).reverse.map(&:id))
    expect(home(max_id: posts[1].id)).to eq([posts[0].id])
  end

  it 'does not add older posts to a since_id read' do
    posts = [50, 40, 30, 20, 10].map { |minutes| note(minutes) }
    HomeFeedEntry.delete_all
    posts.last(2).each { |post| HomeFeedManager.add_status(post) }

    expect(home(since_id: posts[3].id)).to eq([posts[4].id])
  end
end
