# frozen_string_literal: true

require 'rails_helper'

RSpec.describe MergedTimeline do
  let(:user) { create(:actor) }
  let(:other_user) { create(:actor) }

  describe '.merge' do
    it 'creates MergedTimeline from collections' do
      status = create(:activity_pub_object, actor: user)
      reblog = create(:reblog, actor: other_user, object: status)

      merged = described_class.merge([status], [reblog], 10)
      expect(merged).to be_a(described_class)
      expect(merged.count).to eq(2)
    end
  end

  describe '#initialize' do
    it 'merges statuses and reblogs chronologically' do
      old_status = create(:activity_pub_object, actor: user, published_at: 2.hours.ago)
      new_status = create(:activity_pub_object, actor: user, published_at: 1.hour.ago)
      reblog = create(:reblog, actor: other_user, object: old_status, created_at: 30.minutes.ago)

      merged = described_class.new([old_status, new_status], [reblog], 10)

      # Sort is by sort_id descending; the sort_id of a reblog comes from the time of the reblog
      # Reblogs don't remove the original status from the timeline
      expect(merged.items.first).to eq(new_status)
      expect(merged.items).to include(old_status)
      expect(merged.items).to include(reblog)
      expect(merged.count).to eq(3)
    end

    it 'handles empty collections' do
      merged = described_class.new([], [], 10)
      expect(merged.items).to be_empty
    end

    it 'respects limit parameter' do
      statuses = create_list(:activity_pub_object, 5, actor: user)
      merged = described_class.new(statuses, [], 3)
      expect(merged.count).to eq(3)
    end

    it 'keeps both status and reblog when reblog exists for status' do
      status = create(:activity_pub_object, actor: user)
      reblog = create(:reblog, actor: other_user, object: status)

      merged = described_class.new([status], [reblog], 10)
      # Reblogs bypass deduplication, so both the original status and reblog appear
      expect(merged.count).to eq(2)
      expect(merged.items).to include(status)
      expect(merged.items).to include(reblog)
    end
  end

  describe '#to_a' do
    it 'returns items as array' do
      status = create(:activity_pub_object, actor: user)
      merged = described_class.new([status], [], 10)
      expect(merged.to_a).to eq([status])
    end
  end

  describe 'chronological ordering' do
    it 'sorts items by sort_id in descending order' do
      # Snowflake IDを直接指定して決定的な順序を保証する
      oldest_id = Letter::Snowflake.generate_at(3.hours.ago, sequence: 1)
      newest_id = Letter::Snowflake.generate_at(1.hour.ago, sequence: 1)

      oldest_status = create(:activity_pub_object, actor: user, id: oldest_id)
      newest_status = create(:activity_pub_object, actor: user, id: newest_id)
      # reblogのsort_idはtimeline_id(created_atベース)で決まる
      middle_reblog = create(:reblog, actor: other_user,
                                      object: create(:activity_pub_object, actor: user),
                                      created_at: 2.hours.ago)

      merged = described_class.new([oldest_status, newest_status], [middle_reblog], 10)

      # newest_status: 1時間前のSnowflake ID → 最大
      # middle_reblog: 2時間前のtimeline_id → 中間
      # oldest_status: 3時間前のSnowflake ID → 最小
      expect(merged.items[0]).to eq(newest_status)
      expect(merged.items[1]).to eq(middle_reblog)
      expect(merged.items[2]).to eq(oldest_status)
    end
  end

  describe 'immutability' do
    it 'is immutable' do
      status = create(:activity_pub_object, actor: user)
      merged = described_class.new([status], [], 10)
      expect(merged).to be_frozen
    end
  end
end
