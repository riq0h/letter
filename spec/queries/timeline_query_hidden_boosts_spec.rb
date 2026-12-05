# frozen_string_literal: true

require 'rails_helper'

# フォロー中の人のブーストでも、元の投稿の作者をブロック・ミュート・ドメインブロックしていればホームに出さない
# (MastodonのFeedManager#filter_from_homeと同じ)
RSpec.describe TimelineQuery do
  let!(:user) { create(:actor, local: true) }
  let(:friend) { create(:actor, :remote) }
  let(:author) { create(:actor, :remote, domain: 'hidden.example', ap_id: 'https://hidden.example/users/rin') }
  let(:other_author) { create(:actor, :remote) }
  let!(:hidden_boost) { Reblog.create!(actor: friend, object: create(:activity_pub_object, :note, actor: author)) }
  let!(:normal_boost) { Reblog.create!(actor: friend, object: create(:activity_pub_object, :note, actor: other_author)) }

  before { create(:follow, :accepted, actor: user, target_actor: friend) }

  def home
    described_class.new(user, limit: 40).build_home_timeline
  end

  shared_examples 'hides the boost of the hidden author' do
    it 'from the home timeline built from the posts' do
      expect(HomeFeedManager.populated?).to be(false)
      expect(home).to include(normal_boost)
      expect(home).not_to include(hidden_boost)
    end

    context 'when the home feed is populated' do
      before do
        HomeFeedManager.add_reblog(hidden_boost)
        HomeFeedManager.add_reblog(normal_boost)
      end

      it 'from the home timeline' do
        expect(home).to include(normal_boost)
        expect(home).not_to include(hidden_boost)
      end

      it 'from the streaming of new home items' do
        query = described_class.new(user)

        expect(query.home_feed_item(normal_boost.timeline_id)).to eq(normal_boost)
        expect(query.home_feed_item(hidden_boost.timeline_id)).to be_nil
      end

      it 'from the streaming of edits to posts in the home timeline' do
        query = described_class.new(user)

        expect(query.home_feed_includes?(normal_boost.object_id)).to be(true)
        expect(query.home_feed_includes?(hidden_boost.object_id)).to be(false)
      end
    end
  end

  context 'when the author is blocked' do
    before { create(:block, actor: user, target_actor: author) }

    it_behaves_like 'hides the boost of the hidden author'
  end

  context 'when the author is muted' do
    before { create(:mute, actor: user, target_actor: author) }

    it_behaves_like 'hides the boost of the hidden author'
  end

  context "when the author's domain is blocked" do
    before { create(:domain_block, actor: user, domain: 'hidden.example') }

    it_behaves_like 'hides the boost of the hidden author'
  end
end
