# frozen_string_literal: true

require 'vips'
require 'digest'

class ActorImageProcessor
  include SsrfProtection
  include BlobStorage

  AVATAR_SIZE = 400
  AVATAR_THUMBNAIL_SIZE = 48
  # libvipsで読めなかったアバターを、そのまま使ってよい形式(スクリプトを含みえないラスタ画像)
  RASTER_IMAGE_TYPES = %w[image/jpeg image/png image/gif image/webp image/avif image/heic image/heif].freeze
  # 元URLに届くかを確かめた結果を覚えておく時間。届かなかった結果は短くし、一時的な失敗から早く戻す
  ACCESSIBLE_TTL = 24.hours
  INACCESSIBLE_TTL = 2.hours
  # 同じアクターについて、確認のジョブを重ねて積まない時間。確認の結果が消えたら次の確認を積めるよう、
  # 結果を覚えておく時間の短いほうに合わせる
  PREFETCH_DEDUP_TTL = INACCESSIBLE_TTL
  # 届かなかった元URLの印を残す時間。確認の結果が消えた後も、次の確認が終わるまでは既定のアイコンを返す
  UNREACHABLE_MARK_TTL = 7.days
  # 表示をきっかけに積む確認ジョブの優先度。数の小さいほうが先に実行されるので、
  # 受信や配送のジョブ(既定の0)を先に流す
  PREFETCH_PRIORITY = 10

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

  # 表示に使うアバターのURL。相手のサーバへの確認はここでは行わない。
  # 添付が無いときは元のURLを返し、元のURLに届かないと分かっているときだけ既定のアイコンを返す。
  # 確認の結果が残っていなければ、確認をジョブ(PrefetchRemoteAvatarJob)に任せる。その間は、
  # 前の確認で届かなかった元URLなら既定のアイコンを、まだ確かめていない元URLならそのURLを返す
  def avatar_url(skip_accessibility_check: false)
    return attached_avatar_url if actor.avatar.attached?

    remote_avatar_url = actor.extract_remote_image_url('icon')
    return default_avatar_url if remote_avatar_url.blank?
    return remote_avatar_url if skip_accessibility_check

    case Rails.cache.read(accessibility_cache_key(remote_avatar_url))
    when false
      default_avatar_url
    when nil
      enqueue_avatar_prefetch
      Rails.cache.exist?(unreachable_mark_key(remote_avatar_url)) ? default_avatar_url : remote_avatar_url
    else
      remote_avatar_url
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

  # アバター未取り込みのリモートアクターについて、元URLに届くかの確認をジョブに任せる
  # (投稿を受信したときと、まだ確かめていないアバターを表示したときに呼ぶ)。
  # 確認の結果が残っている間は積まない。同じアクターについて積むのは PREFETCH_DEDUP_TTL に1回
  def enqueue_avatar_prefetch
    return if actor.local? || !actor.persisted? || actor.avatar.attached?

    remote_avatar_url = actor.extract_remote_image_url('icon')
    return if remote_avatar_url.blank?
    return unless Rails.cache.read(accessibility_cache_key(remote_avatar_url)).nil?
    return unless Rails.cache.write("avatar_prefetch:#{actor.id}", true, expires_in: PREFETCH_DEDUP_TTL, unless_exist: true)

    PrefetchRemoteAvatarJob.set(priority: PREFETCH_PRIORITY).perform_later(actor.id)
  rescue StandardError => e
    Rails.logger.debug { "Avatar prefetch enqueue skipped for actor #{actor.id}: #{e.message}" }
  end

  # 元URLに届くかを確かめて結果を覚える(ジョブから呼ぶ)。届かなければ(多くは相手がアバターを
  # 差し替えてURLが古くなった404)、アクターを取得し直すジョブを積み、新しいアバターを取り込ませる
  def check_remote_avatar
    return if actor.local? || actor.avatar.attached?

    remote_avatar_url = actor.extract_remote_image_url('icon')
    return if remote_avatar_url.blank?

    accessible = remote_image_accessible_cached?(remote_avatar_url)
    mark_unreachable(remote_avatar_url, !accessible)
    enqueue_avatar_refresh unless accessible
    accessible
  end

  private

  attr_reader :actor

  def default_avatar_url
    "#{Rails.application.config.activitypub.base_url}/icon.png"
  end

  def attached_avatar_url
    # Cloudflare R2のカスタムドメインを使用
    if ENV['S3_ENABLED'] == 'true' && ENV['S3_ALIAS_HOST'].present?
      "https://#{ENV.fetch('S3_ALIAS_HOST', nil)}/#{actor.avatar.blob.key}"
    else
      Rails.application.routes.url_helpers.url_for(actor.avatar)
    end
  end

  def accessibility_cache_key(url)
    "avatar_accessibility:#{Digest::SHA256.hexdigest(url)}"
  end

  def unreachable_mark_key(url)
    "avatar_unreachable:#{Digest::SHA256.hexdigest(url)}"
  end

  # 届かなかった元URLに印を付け、届いたら消す
  def mark_unreachable(url, unreachable)
    if unreachable
      Rails.cache.write(unreachable_mark_key(url), true, expires_in: UNREACHABLE_MARK_TTL)
    else
      Rails.cache.delete(unreachable_mark_key(url))
    end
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

    cache_key = accessibility_cache_key(url)

    cached_result = Rails.cache.read(cache_key)
    return cached_result unless cached_result.nil?

    # キャッシュされていない場合は実際にチェックしてキャッシュ。
    # 成功は長め・失敗は短め。一過性の失敗から早く回復させつつ、死活ホストへのHEAD多発も避ける。
    accessible = remote_image_accessible?(url)
    ttl = accessible ? ACCESSIBLE_TTL : INACCESSIBLE_TTL
    Rails.cache.write(cache_key, accessible, expires_in: ttl)
    accessible
  end

  # リモート画像の可用性をチェック
  def remote_image_accessible?(url)
    return false if url.blank?
    return false unless validate_url_for_ssrf!(url)

    response = OutboundHttp.request(:head, url, headers: { 'User-Agent' => InstanceConfig.user_agent(:web) },
                                                open_timeout: 3, read_timeout: 5)
    # 2xx (成功) または 3xx (リダイレクト) を有効とみなす
    (200..399).cover?(response.code)
  rescue StandardError => e
    Rails.logger.warn "Failed to check remote image accessibility for #{url}: #{e.message}"
    false
  end
end
