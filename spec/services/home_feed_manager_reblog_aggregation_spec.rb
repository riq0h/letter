# frozen_string_literal: true

require 'rails_helper'

# ホームで同じ投稿をまとめて見せる(Mastodonの「ブーストをまとめる」。FeedManager#add_to_feed と同じ)。
# 新しい方から REBLOG_FALLOFF 件(Mastodonの2倍の160件)の中に同じ投稿があれば、重ねて入れない
RSpec.describe HomeFeedManager do
  let!(:user) { create(:actor, local: true) }
  let(:friends) { create_list(:actor, 2, :remote) }
  let(:author) { create(:actor, :remote) }
  let(:post) { create(:activity_pub_object, :note, :remote, actor: author) }

  before { friends.each { |friend| create(:follow, :accepted, actor: user, target_actor: friend) } }

  def boost(by)
    Reblog.create!(actor: by, object: post)
  end

  def entries_for_post
    HomeFeedEntry.where(object_id: post.id.to_s)
  end

  it 'shows a post boosted by several followed accounts only once' do
    described_class.add_reblog(boost(friends[0]))
    described_class.add_reblog(boost(friends[1]))

    expect(entries_for_post.count).to eq(1)
  end

  context 'when the author is followed too' do
    before { create(:follow, :accepted, actor: user, target_actor: author) }

    it 'does not add a boost of a post that is already near the top' do
      described_class.add_status(post)
      described_class.add_reblog(boost(friends[0]))

      expect(entries_for_post.pluck(:reblog_id)).to eq([nil])
    end

    it 'does not add the post itself when a boost of it arrived first and is near the top' do
      described_class.add_reblog(boost(friends[0]))
      described_class.add_status(post)

      expect(entries_for_post.count).to eq(1)
      expect(entries_for_post.first.reblog_id).to be_present
    end
  end

  it 'adds the boost again once the earlier entry has gone past the latest entries' do
    described_class.add_reblog(boost(friends[0]))
    newer = Array.new(described_class::REBLOG_FALLOFF) do |index|
      { sort_id: Letter::Snowflake.generate_at(1.hour.from_now, sequence: index), object_id: "newer-#{index}",
        reblog_id: nil, actor_id: friends[0].id, created_at: Time.current }
    end
    HomeFeedEntry.insert_all(newer)

    described_class.add_reblog(boost(friends[1]))

    expect(entries_for_post.count).to eq(2)
  end

  # まとめていた同じ投稿を入れ直す。後から届いたブーストを入れ直すのは FeedManager#remove_from_feed と同じ。
  # 元の投稿も入れ直す(Mastodonはしない)
  describe 'when the boost shown for the post is undone' do
    it 'puts back the boost by another followed account that was folded into it' do
      shown = boost(friends[0])
      described_class.add_reblog(shown)
      folded = boost(friends[1])
      described_class.add_reblog(folded)
      allow(StreamingEvent).to receive(:publish_home)

      shown.destroy

      expect(entries_for_post.pluck(:reblog_id)).to eq([folded.id])
      expect(StreamingEvent).not_to have_received(:publish_home)
    end

    # Undo Announce の受信は、ブーストを消す前にホームから外す
    it 'does not put back the undone boost itself while it is still stored' do
      shown = boost(friends[0])
      described_class.add_reblog(shown)

      described_class.remove_reblog(shown.id)

      expect(entries_for_post).to be_empty
    end

    context 'when the author is followed too' do
      before { create(:follow, :accepted, actor: user, target_actor: author) }

      it 'puts back the post itself when no other boost of it is left' do
        shown = boost(friends[0])
        described_class.add_reblog(shown)
        described_class.add_status(post)

        shown.destroy

        expect(entries_for_post.pluck(:reblog_id)).to eq([nil])
      end
    end
  end
end
