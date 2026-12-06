# frozen_string_literal: true

class RemoteEmojiDiscoveryService
  include SsrfProtection

  # 絵文字の一覧(/api/v1/custom_emojis)として読む大きさと、1つのサーバから取り込む件数の上限
  EMOJI_LIST_MAX_SIZE = 8.megabytes
  MAX_EMOJIS_PER_DOMAIN = 10_000

  # サーバの絵文字の一覧(Mastodon互換の /api/v1/custom_emojis)を読み、まだ知らない絵文字を記録する。
  # 画像はここでは取り込まず、表示するときのキャッシュに任せる。新しく記録した件数を返す
  def discover_from_domain(domain, limit: MAX_EMOJIS_PER_DOMAIN)
    return 0 if domain.blank?

    Rails.logger.info "🔍 Discovering emojis from domain: #{domain}"
    @created = 0
    @skip_image_prefetch = true

    emoji_list(domain).first([limit, MAX_EMOJIS_PER_DOMAIN].min).each do |emoji_data|
      process_emoji_data(emoji_data, domain) if emoji_data.is_a?(Hash)
    end
    @created
  rescue StandardError => e
    Rails.logger.warn "Failed to discover emojis from #{domain}: #{e.message}"
    @created.to_i
  ensure
    @skip_image_prefetch = false
  end

  # ActivityPubオブジェクトから絵文字を抽出
  def extract_from_activitypub_object(ap_object, domain)
    return unless ap_object.is_a?(Hash) && ap_object['tag'].present?

    # tagは単一オブジェクト/文字列のこともあるためArray.wrap+Hashガードで正規化する
    emoji_tags = Array.wrap(ap_object['tag']).select { |tag| tag.is_a?(Hash) && tag['type'] == 'Emoji' }

    emoji_tags.each do |emoji_tag|
      process_emoji_tag(emoji_tag, domain)
    end
  end

  private

  def emoji_list(domain)
    response = ssrf_safe_get("https://#{domain}/api/v1/custom_emojis", timeout: 15, max_body_size: EMOJI_LIST_MAX_SIZE)
    return [] unless response&.success?

    emojis_data = JSON.parse(response.body)
    emojis_data.is_a?(Array) ? emojis_data : []
  end

  def process_emoji_data(emoji_data, domain)
    shortcode = emoji_data['shortcode'] || emoji_data['name']&.gsub(/^:|:$/, '')
    url = emoji_data['url'] || emoji_data['static_url']

    return if shortcode.blank? || url.blank?

    create_or_update_remote_emoji(shortcode, url, domain, emoji_data)
  end

  def process_emoji_tag(emoji_tag, domain)
    name = emoji_tag['name']&.gsub(/^:|:$/, '')
    url = emoji_tag.dig('icon', 'url')

    return if name.blank? || url.blank?

    create_or_update_remote_emoji(name, url, domain, emoji_tag)
  end

  def create_or_update_remote_emoji(shortcode, url, domain, metadata = {})
    return unless CustomEmoji.valid_remote_image_url?(url)

    # 既存のリモート絵文字を検索
    existing_emoji = CustomEmoji.find_by(shortcode: shortcode, domain: domain)

    if existing_emoji
      # 保存してあるURLと違うときだけ更新する(表示用の image_url は取り込み済みの画像のURLを返すので、比べない)
      existing_emoji.skip_image_prefetch = @skip_image_prefetch
      existing_emoji.update_remote_image_url!(url, uri: metadata['id'])
    else
      # 新しいリモート絵文字を作成
      emoji = CustomEmoji.new(
        shortcode: shortcode,
        domain: domain,
        image_url: url,
        uri: metadata['id'] || "https://#{domain}/emojis/#{shortcode}",
        disabled: false,
        visible_in_picker: false # リモート絵文字はデフォルトで非表示
      )
      emoji.skip_image_prefetch = @skip_image_prefetch

      if emoji.save
        @created = @created.to_i + 1
        Rails.logger.info "Discovered new remote emoji: :#{shortcode}: from #{domain}"
      else
        Rails.logger.warn "Failed to save remote emoji :#{shortcode}: #{emoji.errors.full_messages.join(', ')}"
      end
    end
  rescue StandardError => e
    Rails.logger.error "Error processing emoji :#{shortcode}: from #{domain}: #{e.message}"
  end
end
