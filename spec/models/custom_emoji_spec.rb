# frozen_string_literal: true

require 'rails_helper'

RSpec.describe CustomEmoji do
  # image_presence等の他バリデーションと切り分けるため shortcode のエラーだけを見る
  def shortcode_errors(emoji)
    emoji.valid?
    emoji.errors[:shortcode]
  end

  describe 'shortcode length validation' do
    it 'accepts a long shortcode (>30 chars) for remote emoji' do
      long = 'plus50yende_tonjiruni_henkoudekimasu' # 35文字
      expect(shortcode_errors(build(:custom_emoji, :remote, shortcode: long))).to be_empty
    end

    it 'accepts a long shortcode for local too (unified limit, so remote copies never break)' do
      expect(shortcode_errors(build(:custom_emoji, :local, shortcode: 'a' * 40))).to be_empty
    end

    it 'rejects a shortcode longer than the max (100)' do
      expect(shortcode_errors(build(:custom_emoji, :remote, shortcode: 'a' * 101))).to be_present
    end

    # Misskeyは1文字の絵文字名を使う
    it 'accepts a one-character shortcode' do
      expect(shortcode_errors(build(:custom_emoji, :remote, shortcode: 'a'))).to be_empty
    end
  end

  # ショートコードは検証の前に小文字にそろえるので、重複は一意索引(shortcode, domain)と同じ比べ方で
  # 確かめる。LOWER()で比べると索引を使えず、絵文字を保存するたびに全件を読む
  describe 'shortcode uniqueness' do
    def emoji_queries(&)
      queries = []
      subscriber = ->(*, payload) { queries << payload[:sql] if payload[:sql].include?('FROM "custom_emojis"') }
      ActiveSupport::Notifications.subscribed(subscriber, 'sql.active_record', &)
      queries
    end

    it 'rejects the same shortcode from the same server, by comparing the stored lowercase shortcodes' do
      create(:custom_emoji, :remote, shortcode: 'blobcat')
      emoji = build(:custom_emoji, :remote, shortcode: 'Blobcat')

      queries = emoji_queries { emoji.valid? }

      expect(emoji.errors[:shortcode]).to be_present
      expect(queries).not_to be_empty
      expect(queries.grep(/LOWER\(/i)).to be_empty
    end

    it 'accepts the same shortcode from another server and as a local emoji' do
      create(:custom_emoji, :remote, shortcode: 'blobcat')

      expect(shortcode_errors(build(:custom_emoji, :remote, shortcode: 'blobcat', domain: 'other.example'))).to be_empty
      expect(shortcode_errors(build(:custom_emoji, :local, shortcode: 'blobcat'))).to be_empty
    end
  end
end
