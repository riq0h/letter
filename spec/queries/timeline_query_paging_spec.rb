# frozen_string_literal: true

require 'rails_helper'

# タイムラインのページング。min_id はその直後から古い順にlimit件(間を飛ばさない)、
# since_id はそれより新しいもののうち最新のlimit件(Mastodonの Paginable・Feed#get と同じ)
RSpec.describe TimelineQuery do
  let!(:user) { create(:actor, local: true) }
  let(:friend) { create(:actor, :remote) }

  def id_at(minutes_ago)
    Letter::Snowflake.generate_at(minutes_ago.minutes.ago, sequence: 0)
  end

  def note(minutes_ago, actor: user, **attributes)
    create(:activity_pub_object, :note, actor: actor, id: id_at(minutes_ago), **attributes)
  end

  def boost(minutes_ago, actor: friend)
    Reblog.create!(actor: actor, object: create(:activity_pub_object, :note, actor: create(:actor, :remote)),
                   created_at: minutes_ago.minutes.ago)
  end

  def ids(items)
    items.map { |item| item.is_a?(Reblog) ? item.timeline_id : item.id }
  end

  describe '#build_public_timeline' do
    let!(:posts) { [50, 40, 30, 20, 10].map { |minutes| note(minutes) } }

    it 'returns the page right after min_id, newest first' do
      result = described_class.new(user, min_id: posts[0].id, limit: 2).build_public_timeline

      expect(ids(result)).to eq([posts[2].id, posts[1].id])
    end

    it 'returns the newest page with since_id' do
      result = described_class.new(user, since_id: posts[0].id, limit: 2).build_public_timeline

      expect(ids(result)).to eq([posts[4].id, posts[3].id])
    end

    it 'keeps min_id results older than max_id' do
      result = described_class.new(user, min_id: posts[0].id, max_id: posts[2].id, limit: 5).build_public_timeline

      expect(ids(result)).to eq([posts[1].id])
    end
  end

  describe '#build_list_timeline' do
    it 'returns the page right after min_id' do
      list = create(:list, actor: user)
      list.list_memberships.create!(actor: friend)
      posts = [40, 30, 20, 10].map { |minutes| note(minutes, actor: friend) }

      result = described_class.new(user, min_id: posts[0].id, limit: 2).build_list_timeline(list)

      expect(ids(result)).to eq([posts[2].id, posts[1].id])
    end
  end

  describe '#build_home_timeline without a home feed' do
    before { create(:follow, :accepted, actor: user, target_actor: friend) }

    it 'returns the posts and boosts right after min_id' do
      oldest = note(50)
      second = boost(40)
      third = note(30)
      boost(20)
      note(10)

      result = described_class.new(user, min_id: oldest.id, limit: 2).build_home_timeline

      expect(ids(result)).to eq([third.id, second.timeline_id])
    end

    it 'does not return the boost given as min_id or since_id again' do
      seen = boost(30)
      newer = note(10)

      expect(ids(described_class.new(user, min_id: seen.timeline_id).build_home_timeline)).to eq([newer.id])
      expect(ids(described_class.new(user, since_id: seen.timeline_id).build_home_timeline)).to eq([newer.id])
    end

    it 'reads the posts of followed tags without loading their ids' do
      tag = create(:tag)
      FollowedTag.create!(actor: user, tag: tag)
      tagged = note(10, actor: create(:actor, :remote))
      ObjectTag.create!(object: tagged, tag: tag)

      allow(ObjectTag).to receive(:where).and_wrap_original do |original, *args|
        relation = original.call(*args)
        allow(relation).to receive(:pluck).and_raise('must not pluck the ids')
        relation
      end

      expect(ids(described_class.new(user).build_home_timeline)).to include(tagged.id)
    end
  end

  describe '#build_home_timeline with a home feed' do
    before { create(:follow, :accepted, actor: user, target_actor: friend) }

    def feed(item)
      item.is_a?(Reblog) ? HomeFeedManager.add_reblog(item, publish: false) : HomeFeedManager.add_status(item, publish: false)
      item
    end

    it 'returns the entries right after min_id, newest first' do
      oldest = feed(note(50))
      second = feed(boost(40))
      third = feed(note(30))
      feed(note(20))
      feed(boost(10))

      result = described_class.new(user, min_id: oldest.id, limit: 2).build_home_timeline

      expect(ids(result)).to eq([third.id, second.timeline_id])
    end

    it 'returns the newest entries with since_id' do
      oldest = feed(note(50))
      feed(note(40))
      third = feed(note(30))
      newest = feed(note(20))

      result = described_class.new(user, since_id: oldest.id, limit: 2).build_home_timeline

      expect(ids(result)).to eq([newest.id, third.id])
    end

    it 'answers with nothing, without the query over all posts, when nothing is newer than min_id' do
      newest = feed(note(10))
      query = described_class.new(user, min_id: newest.id)
      allow(query).to receive(:build_home_timeline_legacy).and_call_original

      expect(query.build_home_timeline).to eq([])
      expect(query).not_to have_received(:build_home_timeline_legacy)
    end

    it 'reads further when the entries it read are all hidden' do
      visible = feed(note(90))
      (1..45).each { |minutes| feed(note(minutes, actor: friend, visibility: 'direct')) }

      result = described_class.new(user, limit: 3).build_home_timeline

      expect(ids(result)).to eq([visible.id])
    end

    it 'reads further from min_id when the entries it read are all hidden' do
      seen = feed(note(90))
      (10..54).each { |minutes| feed(note(minutes, actor: friend, visibility: 'direct')) }
      newer = feed(note(5))
      feed(note(1))

      result = described_class.new(user, min_id: seen.id, limit: 1).build_home_timeline

      expect(ids(result)).to eq([newer.id])
    end
  end
end
