# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Tag do
  describe 'name validation' do
    it 'accepts names that contain a letter, with a hyphen only inside' do
      %w[ruby 123abc abc123 foo-bar foo_ ラーメン].each do |name|
        expect(described_class.new(name: name)).to be_valid, name
      end
    end

    it 'rejects numbers only, punctuation and a hyphen at the end' do
      %w[123 ラーメン。 foo- -foo].each do |name|
        expect(described_class.new(name: name)).not_to be_valid, name
      end
    end
  end

  # 名前は検証の前に小文字にそろえるので、重複は一意索引(name)と同じ比べ方で確かめる。
  # LOWER()で比べると索引を使えず、タグを保存するたびに全件を読む
  describe 'name uniqueness' do
    def tag_queries(&)
      queries = []
      subscriber = ->(*, payload) { queries << payload[:sql] if payload[:sql].include?('FROM "tags"') }
      ActiveSupport::Notifications.subscribed(subscriber, 'sql.active_record', &)
      queries
    end

    it 'rejects a name that differs only in case, by comparing the stored lowercase names' do
      create(:tag, name: 'ruby')
      tag = described_class.new(name: 'Ruby')

      queries = tag_queries { tag.valid? }

      expect(tag.errors[:name]).to be_present
      expect(queries).not_to be_empty
      expect(queries.grep(/LOWER\(/i)).to be_empty
    end
  end

  describe '.normalize' do
    it 'folds width and case, and drops characters that a name cannot have' do
      expect(described_class.normalize('ＲＵＢＹ')).to eq('ruby')
      expect(described_class.normalize('#ラーメン。')).to eq('ラーメン')
      expect(described_class.normalize('foo bar')).to eq('foobar')
      expect(described_class.normalize('#Foo-')).to eq('foo')
      expect(described_class.normalize('foo-bar')).to eq('foo-bar')
    end
  end

  describe '.find_or_create_by_display_name' do
    it 'stores the normalized name and keeps the written form as the display name' do
      tag = described_class.find_or_create_by_display_name('Ruby')

      expect(tag.name).to eq('ruby')
      expect(tag.display_name).to eq('Ruby')
    end

    it 'normalizes a name received from another server instead of rejecting it' do
      tag = described_class.find_or_create_by_display_name('#ラーメン。')

      expect(tag.name).to eq('ラーメン')
      expect(tag.display_name).to be_nil
    end

    it 'returns nil for a name without a letter, even if such a tag is already stored' do
      described_class.new(name: '39').save!(validate: false)

      expect(described_class.find_or_create_by_display_name('39')).to be_nil
      expect(described_class.find_or_create_by_display_name('123')).to be_nil
      expect(described_class.where(name: '123')).to be_empty
    end
  end

  # 規則を変える前に保存されたタグも、使用数の更新やフォロー・注目のタグの参照ではエラーにならない
  describe 'a tag stored under the earlier rule' do
    let!(:tag) do
      described_class.new(name: 'ラーメン。').tap { |legacy| legacy.save!(validate: false) }
    end

    it 'still counts its uses' do
      object_tag = ObjectTag.create!(object: create(:activity_pub_object), tag: tag)
      expect(tag.reload.usage_count).to eq(1)

      object_tag.destroy!
      expect(tag.reload.usage_count).to eq(0)
    end

    it 'can still be found, followed and featured' do
      actor = create(:actor, local: true)

      expect(described_class.find_or_create_by(name: 'ラーメン。')).to eq(tag)
      expect(FollowedTag.create!(actor: actor, tag: tag)).to be_persisted
      expect(FeaturedTag.create!(actor: actor, tag: tag)).to be_persisted
    end
  end
end
