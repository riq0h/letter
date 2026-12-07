# frozen_string_literal: true

require 'vips'
require 'digest'

class ActorImageProcessor
  include SsrfProtection
  include BlobStorage

  AVATAR_SIZE = 400
  AVATAR_THUMBNAIL_SIZE = 48
  # 元のURLに届くかを確かめた結果を新しいとみなす時間。届いた結果は長め、届かなかった結果は短めにして、
  # 一時的な失敗から早く戻しつつ、落ちているホストへ何度も問い合わせない
  ACCESSIBLE_FRESH_FOR = 24.hours
  INACCESSIBLE_FRESH_FOR = 2.hours
  # 古くなった結果も、確かめ直すまでの表示に使うので、これだけの間は残す
  ACCESSIBILITY_RETENTION = 7.days
  # 届かなかった元のURLの印を残す時間。確かめた結果が残っていなくても、次に確かめ終わるまでは既定のアイコンを返す
  UNREACHABLE_MARK_TTL = 7.days
  # 表示をきっかけに確かめるジョブを積む間隔(アクターごと)。届かなかった結果を新しいとみなす時間に合わせ、
  # 結果が古くなったら次のジョブを積めるようにする
  AVATAR_CHECK_INTERVAL = INACCESSIBLE_FRESH_FOR
  # 受信をきっかけに確かめるジョブを積む間隔(アクターごと)
  AVATAR_PREFETCH_INTERVAL = 24.hours
  # 表示をきっかけに積む確認ジョブの優先度。数の小さいほうが先に実行されるので、
  # 受信や配送のジョブ(既定の0)を先に流す
  DISPLAY_CHECK_PRIORITY = 10
  # libvipsで読めなかったアバターを、そのまま使ってよい形式(スクリプトを含みえないラスタ画像)
  RASTER_IMAGE_TYPES = %w[image/jpeg image/png image/gif image/webp image/avif image/heic image/heif].freeze

  def initialize(actor)
    @actor = actor
  end

  # 自分のアバターは、処理できなければ UploadedMediaSanitizer::Error を投げる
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
  ensure
    # 変換した画像を読むために開いたファイルを閉じる(呼び出し元から渡されたioは閉じない)
    processed[:io].close if processed && !processed[:io].equal?(io)
  end

  # 自分のヘッダーは、EXIFの向きに合わせて回し、メタデータ(位置情報・機器の情報など)を外してから保存する
  # (投稿に付ける画像と同じ。Mastodonもヘッダーを書き出し直す)。書き出せなければ
  # UploadedMediaSanitizer::Error を投げる。他サーバのアカウントのヘッダーは、受け取ったまま保存する
  def attach_header_with_folder(io:, filename:, content_type:, source_url: nil)
    cleaned = actor.local? ? clean_header_image(io, filename) : nil
    upload = cleaned ? cleaned.slice(:io, :filename, :content_type) : { io: io, filename: filename, content_type: content_type }
    blob = create_storage_blob(**upload, folder: 'header', metadata: source_url ? { 'source_url' => source_url } : {})
    actor.header.attach(blob)

    # ヘッダ更新をActivityPubで配信
    distribute_profile_update_after_image_change('header')
  ensure
    if cleaned
      cleaned[:io].close
      cleaned[:tempfile].unlink
    end
  end

  # 自分のアバター・ヘッダー(kind は :avatar か :header)を外す。画像のファイルはジョブで消す。
  # 外したことは、プロフィールの更新として他サーバへ配る
  def remove_image(kind)
    attachment = actor.public_send(kind)
    return unless attachment.attached?

    attachment.purge_later
    distribute_profile_update_after_image_change(kind.to_s)
  end

  # 表示に使うアバターのURL。相手のサーバへはここでは問い合わせない。
  # 取り込んでいない相手のアバターは、最後に確かめた結果(check_remote_avatar)だけを見て決める。
  # 届かないと分かっているものと、届かなかった印の付いた元のURLは既定のアイコンにし、それ以外は元のURLを返す。
  # 確かめたことが無いか、結果が古ければ、確かめるジョブ(PrefetchRemoteAvatarJob)を積む
  def avatar_url(skip_accessibility_check: false)
    return attached_avatar_url if actor.avatar.attached?

    remote_avatar_url = actor.extract_remote_image_url('icon')
    return default_avatar_url if remote_avatar_url.blank?
    return remote_avatar_url if skip_accessibility_check

    accessible, fresh = known_accessibility(remote_avatar_url)
    enqueue_avatar_check unless fresh
    return default_avatar_url if accessible == false
    return default_avatar_url if accessible.nil? && Rails.cache.exist?(unreachable_mark_key(remote_avatar_url))

    remote_avatar_url
  rescue StandardError
    default_avatar_url
  end

  # 取り込んでいないアバターの元のURLに届くかを確かめて、結果を覚える(相手のサーバへHEADを送る。
  # ジョブと、プッシュ通知のアイコンを決めるところから呼ぶ)。新しい結果があれば問い合わせない。
  # 届かなければ(多くは相手がアバターを差し替えてURLが古くなった404)、アクターを取得し直すジョブを積み、
  # 新しいアバターを取り込ませる
  def check_remote_avatar
    return if actor.local? || actor.avatar.attached?

    url = actor.extract_remote_image_url('icon')
    return if url.blank?

    accessible, fresh = known_accessibility(url)
    unless fresh
      accessible = remote_image_accessible?(url)
      Rails.cache.write(accessibility_cache_key(url), { 'accessible' => accessible, 'checked_at' => Time.current.to_i },
                        expires_in: ACCESSIBILITY_RETENTION)
      mark_unreachable(url, !accessible)
    end
    enqueue_avatar_refresh unless accessible
    accessible
  end

  def header_url
    # ヘッダーが添付されている場合はActiveStorageから取得（ローカル・外部問わず）
    if actor.header.attached?
      BlobStorage.public_url(actor.header)
    else
      # ヘッダーが添付されていない場合のみraw_dataから取得
      actor.extract_remote_image_url('image')
    end
  rescue StandardError
    nil
  end

  # 受信時の先回り: アバター未取り込みのリモートアクターから投稿が届いたら、元のURLに届くかの確認
  # (check_remote_avatar)をジョブに任せる。元のURLが古くなっていれば、そこでアクターを取得し直すジョブが
  # 積まれるので、初めて表示するときには正しいアバターが揃う。
  # 新しい結果が残っている間は積まない。同じアクターについて積むのは AVATAR_PREFETCH_INTERVAL に1回
  def enqueue_avatar_prefetch
    return if actor.local? || !actor.persisted? || actor.avatar.attached?

    remote_avatar_url = actor.extract_remote_image_url('icon')
    return if remote_avatar_url.blank?
    return if known_accessibility(remote_avatar_url).last
    return unless Rails.cache.write("avatar_prefetch:#{actor.id}", true, expires_in: AVATAR_PREFETCH_INTERVAL,
                                                                         unless_exist: true)

    PrefetchRemoteAvatarJob.perform_later(actor.id)
  rescue StandardError => e
    Rails.logger.debug { "Avatar prefetch enqueue skipped for actor #{actor.id}: #{e.message}" }
  end

  private

  attr_reader :actor

  def default_avatar_url
    "#{Rails.application.config.activitypub.base_url}/icon.png"
  end

  def attached_avatar_url
    BlobStorage.public_url(actor.avatar)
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

  # アバターを400px正方形PNGへ再エンコードして返す。EXIFの向きに合わせて回し、ICCプロファイル以外の
  # メタデータ(位置情報・機器の情報など)は書き出さない(Mastodonと同じ)。
  # 返り値は { io:, content_type:, filename: }。成功時はPNGに揃え(mediaType/Content-Type/
  # 実バイトが一致し、Misskey等の厳格なメディアプロキシでも壊れない)、libvips失敗時は、
  # 他サーバのアカウントのアバターに限って元の画像・元のtype/filenameにフォールバックする。
  # 自分のアバターは、元の画像をメタデータごと公開しないよう、UploadedMediaSanitizer::Error を投げる
  def process_avatar_image(io, fallback_filename:, fallback_content_type:)
    temp_input = copy_to_tempfile(io, 'avatar_input')

    # 向きを直し、短い辺を合わせて拡大・縮小し、中央から正方形に切り出す
    image = Vips::Image.thumbnail(temp_input.path, AVATAR_SIZE, height: AVATAR_SIZE, crop: :centre)
    image = UploadedMediaSanitizer.without_metadata(image)

    # 出力用一時ファイル
    temp_output = Tempfile.new(['avatar_output', '.png'])
    temp_output.close

    # PNGとして保存
    image.write_to_file(temp_output.path, keep: UploadedMediaSanitizer::KEEP_ICC)

    base = File.basename(fallback_filename.to_s, '.*').presence || 'avatar'
    { io: File.open(temp_output.path, 'rb'), content_type: 'image/png', filename: "#{base}.png" }
  rescue StandardError => e
    Rails.logger.warn "Failed to process avatar image with libvips: #{e.message}"
    raise UploadedMediaSanitizer::Error, 'Failed to process image' if actor.local?

    # 変換できない場合は、ラスタ画像の形式なら元の画像・元のtypeをそのまま使う。
    # SVGなど、それ以外の形式は保存しない(公開のストレージから、そのまま開かれうるため)。
    # 相手の名乗った形式だけでなく、中身もラスタ画像でなければ保存しない(画像のURLが返したエラーページなど)。
    # 保存しなければ、次にアクターを取り直したときに、もう一度取りに行く
    return nil unless RASTER_IMAGE_TYPES.include?(fallback_content_type.to_s.split(';').first.to_s.strip.downcase)

    io.rewind
    return nil unless RASTER_IMAGE_TYPES.include?(Marcel::MimeType.for(io))

    io.rewind
    { io: io, content_type: fallback_content_type, filename: fallback_filename }
  ensure
    temp_input&.unlink
    temp_output&.unlink
  end

  # 書き出し直したヘッダーを { io:, filename:, content_type:, tempfile: } で返す。
  # そのまま保存する形式(GIF・動く画像)はnil。ラスタ画像でないファイルは受け付けない
  def clean_header_image(io, filename)
    source = copy_to_tempfile(io, 'header_input')
    type = Marcel::MimeType.for(Pathname.new(source.path))
    raise UploadedMediaSanitizer::Error, 'Failed to process image' unless RASTER_IMAGE_TYPES.include?(type)

    result = UploadedMediaSanitizer.sanitize(source.path, type)
    return nil unless result

    base = File.basename(filename.to_s, '.*').presence || 'header'
    { io: File.open(result.path, 'rb'), filename: "#{base}#{result.extension}", content_type: result.content_type,
      tempfile: result.tempfile }
  ensure
    source&.unlink
  end

  # 渡されたioの中身を一時ファイルに写す(libvipsにパスで渡すため)。ioは先頭に戻しておく
  def copy_to_tempfile(io, name)
    tempfile = Tempfile.new([name, '.tmp'], binmode: true)
    io.rewind
    IO.copy_stream(io, tempfile)
    io.rewind
    tempfile.close
    tempfile
  end

  def distribute_profile_update_after_image_change(image_type)
    return unless actor.local?

    Rails.logger.info "🖼️ #{image_type.capitalize} updated for #{actor.username}, distributing profile update"
    ActorActivityDistributor.new(actor).distribute_profile_update_for_image_change
  rescue StandardError => e
    Rails.logger.error "Failed to distribute profile update after #{image_type} change: #{e.message}"
  end

  # 最後に確かめた結果を [届くか(確かめたことが無ければnil), まだ新しいか] で返す
  def known_accessibility(url)
    cached = Rails.cache.read(accessibility_cache_key(url))
    # 確かめた時刻を持たない結果(真偽値だけ)は、キャッシュに残っている間は新しいものとして扱う
    return [cached, true] if [true, false].include?(cached)
    return [nil, false] unless cached.is_a?(Hash)

    accessible = cached['accessible'] == true
    fresh_for = accessible ? ACCESSIBLE_FRESH_FOR : INACCESSIBLE_FRESH_FOR
    [accessible, Time.current.to_i - cached['checked_at'].to_i < fresh_for.to_i]
  end

  # 表示のときに結果が無いか古ければ、確かめるジョブを優先度を下げて積む。アクターごとに AVATAR_CHECK_INTERVAL に1回だけ
  def enqueue_avatar_check
    return if actor.local? || !actor.persisted?
    return unless Rails.cache.write("avatar_check:#{actor.id}", true, expires_in: AVATAR_CHECK_INTERVAL, unless_exist: true)

    PrefetchRemoteAvatarJob.set(priority: DISPLAY_CHECK_PRIORITY).perform_later(actor.id)
  rescue StandardError => e
    Rails.logger.debug { "Avatar check enqueue skipped for actor #{actor.id}: #{e.message}" }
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
