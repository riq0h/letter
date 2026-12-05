# frozen_string_literal: true

# リモートメディアをダウンロードしてActive Storageにキャッシュするジョブ
class RemoteMediaDownloadJob < ApplicationJob
  include BlobStorage
  include SsrfProtection

  queue_as :default
  # 投稿を保存するトランザクションの中から積まれる。確定してから積み、巻き戻したときは積まない
  self.enqueue_after_transaction_commit = true
  # 同じメディアのジョブが重なると、同じファイルを2回取り込んで添付が2つできるので、1本ずつ流す
  limits_concurrency to: 1, key: ->(media_attachment_id) { media_attachment_id }, duration: 1.hour

  # 取り込む大きさの上限。動画・音声と、それ以外で分ける(Mastodonは99MBと16MB)
  MAX_VIDEO_SIZE = 300.megabytes
  MAX_IMAGE_SIZE = 30.megabytes
  # 次のデータが届くのを待つ時間。合計の時間では打ち切らない
  DOWNLOAD_TIMEOUT = 60

  def perform(media_attachment_id)
    media = MediaAttachment.find_by(id: media_attachment_id)
    return if media.nil? || media.file.attached?
    return if media.remote_url.blank?
    # 扱えない形式のファイルは保存せず、元のURLへのリンクのままにする(Mastodonと同じ)
    return unless media.supported_format?
    return unless validate_url_for_ssrf!(media.remote_url)

    download_and_attach(media)
  rescue StandardError => e
    Rails.logger.warn "RemoteMediaDownloadJob failed for #{media_attachment_id}: #{e.message}"
  end

  private

  def download_and_attach(media)
    max_size = media.video? || media.audio? ? MAX_VIDEO_SIZE : MAX_IMAGE_SIZE

    tempfile = download_to_tempfile(media.remote_url, max_size)
    return unless tempfile

    begin
      content_type = detect_content_type(tempfile, media)

      blob = create_storage_blob(
        io: File.open(tempfile.path, 'rb'),
        filename: media.file_name.presence || "media_#{media.id}",
        content_type: content_type,
        folder: 'cache'
      )

      # 取り込んでいるあいだに、ほかの処理が先に添付していたり、添付自体が消えていたりすれば、
      # こちらで取り込んだ分は捨てる
      current = MediaAttachment.find_by(id: media.id)
      if current.nil? || current.file.attached?
        blob.purge
        return
      end

      media.file.attach(blob)
      media.update_columns(
        processing_status: 'cached',
        file_size: blob.byte_size,
        content_type: content_type
      )

      GenerateVideoThumbnailJob.perform_later(media.id) if media.video? && !media.thumbnail.attached?
      media.fill_placeholder_blurhash { BlurhashGenerator.from_file(tempfile.path) } if media.image?

      Rails.logger.info "📦 Remote media cached: #{media.id} (#{blob.byte_size} bytes)"
    ensure
      tempfile.close!
    end
  end

  # 一時ファイルへ書きながら取り込む。転送は、各段のURLを確かめながら追う。
  # 取れなかったとき、大きさが上限を超えたときはnil
  def download_to_tempfile(url, max_size)
    tempfile = Tempfile.new(['remote_media', '.bin'], binmode: true)

    response = ssrf_safe_get(url, headers: { 'User-Agent' => InstanceConfig.user_agent(:web) },
                                  open_timeout: 10, timeout: DOWNLOAD_TIMEOUT, max_body_size: max_size, to: tempfile)
    raise(response ? "HTTP #{response.code}" : 'blocked or too many redirects') unless response&.success?

    tempfile.rewind
    tempfile
  rescue StandardError => e
    tempfile&.close!
    Rails.logger.warn "RemoteMediaDownloadJob: download failed: #{e.message}"
    nil
  end

  def detect_content_type(tempfile, media)
    detected = Marcel::MimeType.for(tempfile, name: media.file_name)
    detected.presence || media.content_type || 'application/octet-stream'
  end
end
