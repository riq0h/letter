# frozen_string_literal: true

require 'vips'
require 'net/http'
require 'digest'

class ActorImageProcessor
  include SsrfProtection
  include BlobStorage

  AVATAR_SIZE = 400
  AVATAR_THUMBNAIL_SIZE = 48
  # libvipsで読めなかったアバターを、そのまま使ってよい形式(スクリプトを含みえないラスタ画像)
  RASTER_IMAGE_TYPES = %w[image/jpeg image/png image/gif image/webp image/avif image/heic image/heif].freeze

  def initialize(actor)
    @actor = actor
  end

  def attach_avatar_with_folder(io:, filename:, content_type:, source_url: nil)
    # アバターはPNGへ再エンコードされるため、保存するcontent_type/filenameもそれに揃える
    processed = process_avatar_image(io, fallback_filename: filename, fallback_content_type: content_type)
    return unless processed

    # source_url(リモート取得元)をメタデータに記録し、次回以降「URL不変なら再添付しない」判定に使う
    blob = create_storage_blob(io: processed[:io], filename: processed[:filename],
                               content_type: processed[:content_type], folder: 'avatar',
                               metadata: source_url ? { 'source_url' => source_url } : {})
    actor.avatar.attach(blob)

    # アバター更新をActivityPubで配信
    distribute_profile_update_after_image_change('avatar')
  end

  def attach_header_with_folder(io:, filename:, content_type:, source_url: nil)
    blob = create_storage_blob(io: io, filename: filename, content_type: content_type, folder: 'header',
                               metadata: source_url ? { 'source_url' => source_url } : {})
    actor.header.attach(blob)

    # ヘッダ更新をActivityPubで配信
    distribute_profile_update_after_image_change('header')
  end

  def avatar_url(skip_accessibility_check: false)
    # アバターが添付されている場合はActiveStorageから取得（ローカル・外部問わず）
    if actor.avatar.attached?
      # Cloudflare R2のカスタムドメインを使用
      if ENV['S3_ENABLED'] == 'true' && ENV['S3_ALIAS_HOST'].present?
        "https://#{ENV.fetch('S3_ALIAS_HOST', nil)}/#{actor.avatar.blob.key}"
      else
        Rails.application.routes.url_helpers.url_for(actor.avatar)
      end
    else
      # アバターが添付されていない場合はraw_dataから取得を試み、可用性をチェック
      remote_avatar_url = actor.extract_remote_image_url('icon')
      if remote_avatar_url.present?
        # キャッシュされた可用性結果をチェック
        if skip_accessibility_check || remote_image_accessible_cached?(remote_avatar_url)
          remote_avatar_url
        else
          # 到達不可（多くはリモートがアバターを差し替えてURLが陳腐化した404）。
          # アクターを再取得してraw_data/アバターを更新するジョブを投入し、自己修復させる
          enqueue_avatar_refresh
          default_avatar_url
        end
      else
        default_avatar_url
      end
    end
  rescue StandardError
    default_avatar_url
  end

  def header_url
    # ヘッダーが添付されている場合はActiveStorageから取得（ローカル・外部問わず）
    if actor.header.attached?
      # Cloudflare R2のカスタムドメインを使用
      if ENV['S3_ENABLED'] == 'true' && ENV['S3_ALIAS_HOST'].present?
        "https://#{ENV.fetch('S3_ALIAS_HOST', nil)}/#{actor.header.blob.key}"
      else
        Rails.application.routes.url_helpers.url_for(actor.header)
      end
    else
      # ヘッダーが添付されていない場合のみraw_dataから取得
      actor.extract_remote_image_url('image')
    end
  rescue StandardError
    nil
  end

  # 受信時の先回り: アバター未取り込みのリモートアクターから投稿が届いたら、
  # ジョブ内で元URLの到達確認(avatar_url)を済ませる。元URLが陳腐化していれば
  # そこで再取得ジョブが走るため、ユーザが初めて表示する時点で正しいアバターが揃う
  # (表示時にしか確認しないと、初回表示だけ必ずフォールバックになっていた)。
  # 確認はアクターごとに24時間に1回。
  def enqueue_avatar_prefetch
    return if actor.local? || !actor.persisted? || actor.avatar.attached?
    return if actor.extract_remote_image_url('icon').blank?
    return unless Rails.cache.write("avatar_prefetch:#{actor.id}", true, expires_in: 24.hours, unless_exist: true)

    PrefetchRemoteAvatarJob.perform_later(actor.id)
  rescue StandardError => e
    Rails.logger.debug { "Avatar prefetch enqueue skipped for actor #{actor.id}: #{e.message}" }
  end

  private

  attr_reader :actor

  def default_avatar_url
    "#{Rails.application.config.activitypub.base_url}/icon.png"
  end

  # リモートアバターが到達不可のとき、アクター再取得ジョブを投入する。
  # 12時間に1回だけ(unless_existで原子的にデデュプ)投入し、死活ホストへの
  # 多重リクエストや人気アクターでのジョブ重複を防ぐ。
  def enqueue_avatar_refresh
    return if actor.local? || !actor.persisted?
    return unless Rails.cache.write("avatar_refresh:#{actor.id}", true, expires_in: 12.hours, unless_exist: true)

    RefreshRemoteActorJob.perform_later(actor.id)
  rescue StandardError => e
    Rails.logger.debug { "Avatar refresh enqueue skipped for actor #{actor.id}: #{e.message}" }
  end

  # アバターを400px正方形PNGへ再エンコードして返す。
  # 返り値は { io:, content_type:, filename: }。成功時はPNGに揃え(mediaType/Content-Type/
  # 実バイトが一致し、Misskey等の厳格なメディアプロキシでも壊れない)、libvips失敗時は
  # 元の画像・元のtype/filenameにフォールバックする。
  def process_avatar_image(io, fallback_filename:, fallback_content_type:)
    io.rewind

    # 一時ファイルに保存
    temp_input = Tempfile.new(['avatar_input', '.tmp'])
    temp_input.binmode
    temp_input.write(io.read)
    temp_input.close
    io.rewind

    # libvipsで画像を読み込み
    image = Vips::Image.new_from_file(temp_input.path)

    # リサイズ（crop to fill）
    # まず適切な倍率でリサイズしてから中央をクロップ
    scale = [AVATAR_SIZE.to_f / image.width, AVATAR_SIZE.to_f / image.height].max
    resized = image.resize(scale)

    # 中央から正方形をクロップ
    left = [(resized.width - AVATAR_SIZE) / 2, 0].max
    top = [(resized.height - AVATAR_SIZE) / 2, 0].max
    cropped = resized.extract_area(left, top, AVATAR_SIZE, AVATAR_SIZE)

    # 出力用一時ファイル
    temp_output = Tempfile.new(['avatar_output', '.png'])
    temp_output.close

    # PNGとして保存
    cropped.write_to_file(temp_output.path)

    base = File.basename(fallback_filename.to_s, '.*').presence || 'avatar'
    { io: File.open(temp_output.path, 'rb'), content_type: 'image/png', filename: "#{base}.png" }
  rescue StandardError => e
    Rails.logger.warn "Failed to process avatar image with libvips: #{e.message}"
    # 変換できない場合は、ラスタ画像の形式なら元の画像・元のtypeをそのまま使う。
    # SVGなど、それ以外の形式は保存しない(公開のストレージから、そのまま開かれうるため)
    return nil unless RASTER_IMAGE_TYPES.include?(fallback_content_type.to_s.split(';').first.to_s.strip.downcase)

    io.rewind
    { io: io, content_type: fallback_content_type, filename: fallback_filename }
  ensure
    temp_input&.unlink
    temp_output&.unlink
  end

  def distribute_profile_update_after_image_change(image_type)
    return unless actor.local?

    Rails.logger.info "🖼️ #{image_type.capitalize} updated for #{actor.username}, distributing profile update"
    ActorActivityDistributor.new(actor).distribute_profile_update_for_image_change
  rescue StandardError => e
    Rails.logger.error "Failed to distribute profile update after #{image_type} change: #{e.message}"
  end

  # キャッシュされた可用性チェック
  def remote_image_accessible_cached?(url)
    return false if url.blank?

    cache_key = "avatar_accessibility:#{Digest::SHA256.hexdigest(url)}"

    # キャッシュから結果を取得（24時間キャッシュ）
    cached_result = Rails.cache.read(cache_key)
    return cached_result unless cached_result.nil?

    # キャッシュされていない場合は実際にチェックしてキャッシュ。
    # 成功は長め・失敗は短め。一過性の失敗から早く回復させつつ、死活ホストへのHEAD多発も避ける。
    accessible = remote_image_accessible?(url)
    ttl = accessible ? 24.hours : 2.hours
    Rails.cache.write(cache_key, accessible, expires_in: ttl)
    accessible
  end

  # リモート画像の可用性をチェック
  def remote_image_accessible?(url)
    return false if url.blank?
    return false unless validate_url_for_ssrf!(url)

    uri = URI(url)
    http = Net::HTTP.new(uri.host, uri.port)
    http.use_ssl = true if uri.scheme == 'https'
    http.open_timeout = 3
    http.read_timeout = 5

    request = Net::HTTP::Head.new(uri)
    request['User-Agent'] = InstanceConfig.user_agent(:web)

    response = http.request(request)
    # 2xx (成功) または 3xx (リダイレクト) を有効とみなす
    (200..399).cover?(response.code.to_i)
  rescue StandardError => e
    Rails.logger.warn "Failed to check remote image accessibility for #{url}: #{e.message}"
    false
  end
end
