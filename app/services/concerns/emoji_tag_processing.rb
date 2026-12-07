# frozen_string_literal: true

module EmojiTagProcessing
  extend ActiveSupport::Concern

  # 1つの文書(投稿・アカウント・リアクション)から取り込むカスタム絵文字の数の上限。超えた分は取り込まず
  # (取り込んでいない絵文字は :shortcode: のまま表示される)、文書の残りは取り込む。Mastodonには上限が無い
  # (受け取る文書の大きさだけで決まる)。新しい絵文字ごとに画像を取り込むジョブを積むので、1件の文書で
  # 数千の記録とジョブを作らないよう区切る
  MAX_EMOJI_TAGS = 200

  private

  # ActivityPubのtagデータからEmoji型タグを処理し、CustomEmojiレコードを作成する
  def process_emoji_tags(tags_data, domain:)
    # tagは配列とは限らず単一オブジェクトのこともある。Array()は単一Hashを
    # [[key,value],...]に変換してしまい tag['type'] でTypeErrorになるため、
    # Array.wrap でHashをそのまま1要素配列にし、Hash要素のみ対象にする
    tags = Array.wrap(tags_data)
    emoji_tags = tags.select { |tag| tag.is_a?(Hash) && tag['type'] == 'Emoji' }.first(MAX_EMOJI_TAGS)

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
    # ハンドルを失ったアカウントのドメインは、どのサーバも表さないので、そのドメインの絵文字としては記録しない
    return if domain.blank? || domain == Actor::INVALID_HANDLE_DOMAIN
    return unless CustomEmoji.valid_remote_image_url?(icon_url)

    existing = CustomEmoji.find_by(shortcode: shortcode, domain: domain)
    if existing
      # 保存してあるURLと違うときだけ更新する(表示用の image_url は取り込み済みの画像のURLを返すので、比べない)
      existing.update_remote_image_url!(icon_url)
    else
      create_remote_emoji(shortcode, domain, icon_url)
    end
  rescue ActiveRecord::RecordInvalid => e
    # ショートコードに使えない文字があるなど、相手のサーバの絵文字が保存できる形でなかった
    Rails.logger.warn "⚠️ Ignored emoji tag :#{shortcode}: from #{domain}: #{e.message}"
  rescue StandardError => e
    Rails.logger.error "❌ Failed to process emoji tag :#{shortcode}: from #{domain}: #{e.class}: #{e.message}"
  end

  # 同じ絵文字を使った文書が同時に届くと、ほかの処理が先に作ることがある(一意の索引か検証に当たる)。
  # そのときは、作られた絵文字を使う
  def create_remote_emoji(shortcode, domain, icon_url)
    CustomEmoji.create!(shortcode: shortcode, domain: domain, image_url: icon_url, visible_in_picker: false, disabled: false)
  rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid
    created = CustomEmoji.find_by(shortcode: shortcode, domain: domain)
    raise unless created

    created.update_remote_image_url!(icon_url)
  end
end
