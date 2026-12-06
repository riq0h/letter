# frozen_string_literal: true

module MediaSerializer
  extend ActiveSupport::Concern

  # Mastodon API互換のメディアタイプ（Moshidon等はこれ以外をnullとして扱う）
  MASTODON_MEDIA_TYPES = %w[image gifv video audio].freeze

  private

  def serialized_media_attachments(status)
    # 防御的プログラミング: 常に配列を返し、nullは返さない
    return [] unless status.respond_to?(:media_attachments)
    return [] if status.media_attachments.nil?

    # 編集で外した添付は投稿に付いたまま残るので、今載っているものだけを載せる順に返す
    current = status.respond_to?(:ordered_media_attachments) ? status.ordered_media_attachments : status.media_attachments
    attachments = current.filter_map do |media|
      serialize_single_media_attachment(media)
    end

    # 常に配列であることを保証
    attachments.is_a?(Array) ? attachments : []
  rescue StandardError => e
    Rails.logger.warn "Failed to serialize media attachments for status #{status.id}: #{e.message}"
    Rails.logger.warn "Backtrace: #{e.backtrace.first(3).join(', ')}"
    [] # エラー時は常に空配列を返す
  end

  # 単一メディアのシリアライズ（MediaController用公開メソッド）
  def serialized_media_attachment(media)
    serialize_single_media_attachment(media)
  end

  def serialize_single_media_attachment(media)
    # メディアの存在をバリデート
    return nil unless media

    resolved_url = resolve_media_url(media)
    resolved_preview = resolve_preview_url(media)

    {
      id: media.id.to_s,
      type: mastodon_media_type(media.media_type),
      url: resolved_url,
      preview_url: resolved_preview.presence || (media.image? ? resolved_url : nil),
      remote_url: media.remote_url.to_s,
      meta: build_media_meta(media),
      description: media.description.to_s,
      # 使える形でないblurhash(他サーバから届いた値をそのまま保存したものなど)は返さず、nullにする。
      # 値が無いときもnull(Mastodonと同じ)
      blurhash: (media.blurhash if BlurhashGenerator.supported?(media.blurhash))
    }
  rescue StandardError => e
    Rails.logger.warn "Failed to serialize media attachment #{media&.id}: #{e.message}"
    nil
  end

  def resolve_media_url(media)
    if media.file.attached?
      media.url
    elsif media.remote_url.present?
      media_proxy_url(media.proxy_param)
    else
      ''
    end
  rescue StandardError
    media&.remote_url || ''
  end

  # 縮小版(サムネイル)のURL。サムネイルの無い動画・音声は、ファイルそのものを画像として読ませないよう
  # nil にする(取り込みの後にサムネイルができれば、そのURLを返す)
  def resolve_preview_url(media)
    if media.thumbnail.attached?
      media.preview_url
    elsif media.file.attached? && media.image?
      media.url
    elsif media.remote_url.present? && media.image?
      media_proxy_small_url(media.proxy_param)
    end
  rescue StandardError
    nil
  end

  def media_proxy_url(proxy_param)
    Rails.application.routes.url_helpers.media_proxy_url(proxy_param)
  end

  def media_proxy_small_url(proxy_param)
    Rails.application.routes.url_helpers.media_proxy_small_url(proxy_param)
  end

  def build_media_meta(media)
    original = build_original_meta(media)
    small = build_small_meta(media)
    focus = extract_focus_point(media)

    # ディメンション情報もfocusもない場合はnilを返す
    return nil if original.empty? && small.empty? && focus.nil?

    meta = { original: original, small: small }
    meta[:focus] = focus if focus
    meta
  end

  def build_original_meta(media)
    return {} unless known_dimensions?(media)

    {
      width: media.width,
      height: media.height,
      size: "#{media.width}x#{media.height}",
      aspect: (media.width.to_f / media.height).round(2)
    }
  end

  def build_small_meta(media)
    return {} unless known_dimensions?(media)

    if media.width > 400
      small_height = (media.height * 400 / media.width).round
      {
        width: 400,
        height: small_height,
        size: "400x#{small_height}",
        aspect: (media.width.to_f / media.height).round(2)
      }
    else
      build_original_meta(media)
    end
  end

  # 幅と高さが分かっているか。分からない(空か0の)ときは、寸法を出さない
  def known_dimensions?(media)
    media.width.to_i.positive? && media.height.to_i.positive?
  end

  def extract_focus_point(media)
    return nil if media.metadata.blank?

    parsed = media.metadata.is_a?(String) ? JSON.parse(media.metadata) : media.metadata
    focus_x = parsed['focus_x'] || parsed['focusX']
    focus_y = parsed['focus_y'] || parsed['focusY']

    return nil unless focus_x && focus_y

    { x: focus_x.to_f, y: focus_y.to_f }
  rescue JSON::ParserError
    nil
  end

  def mastodon_media_type(type)
    MASTODON_MEDIA_TYPES.include?(type) ? type : 'unknown'
  end
end
