# frozen_string_literal: true

module EmojiTagProcessing
  extend ActiveSupport::Concern

  private

  # ActivityPubのtagデータからEmoji型タグを処理し、CustomEmojiレコードを作成する
  def process_emoji_tags(tags_data, domain:)
    # tagは配列とは限らず単一オブジェクトのこともある。Array()は単一Hashを
    # [[key,value],...]に変換してしまい tag['type'] でTypeErrorになるため、
    # Array.wrap でHashをそのまま1要素配列にし、Hash要素のみ対象にする
    tags = Array.wrap(tags_data)
    emoji_tags = tags.select { |tag| tag.is_a?(Hash) && tag['type'] == 'Emoji' }

    emoji_tags.each do |emoji_tag|
      process_single_emoji_tag(emoji_tag, domain)
    end
  end

  def process_single_emoji_tag(emoji_tag, domain)
    # ショートコードは慣例上ケース非依存。照合側(EmojiPresenter)がdowncaseするため、
    # 保存時もdowncaseして揃える（大文字のtag nameを送る非準拠サーバ対策）
    shortcode = emoji_tag['name']&.gsub(/^:|:$/, '')&.downcase
    icon_url = emoji_tag.dig('icon', 'url')

    return unless shortcode.present? && icon_url.present?
    return if domain.blank?
    return unless CustomEmoji.valid_remote_image_url?(icon_url)

    existing = CustomEmoji.find_by(shortcode: shortcode, domain: domain)
    if existing
      # URLが変更されている場合は更新
      existing.update!(image_url: icon_url) if existing.image_url != icon_url
    else
      CustomEmoji.create!(
        shortcode: shortcode,
        domain: domain,
        image_url: icon_url,
        visible_in_picker: false,
        disabled: false
      )
    end
  rescue StandardError => e
    Rails.logger.error "Failed to process emoji tag :#{shortcode}: from #{domain}: #{e.message}"
  end
end
