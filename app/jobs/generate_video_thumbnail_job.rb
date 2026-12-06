# frozen_string_literal: true

class GenerateVideoThumbnailJob < ApplicationJob
  include BlobStorage
  include SsrfProtection

  # 他サーバから取るサムネイルの大きさの上限(Mastodonの16MBの2倍)
  MAX_THUMBNAIL_SIZE = 32.megabytes

  queue_as :media

  # 同じ動画では1つずつ動かし、後のジョブはサムネイルが付いているのを見て何もせず終わる
  limits_concurrency to: 1, key: ->(media_attachment_id) { media_attachment_id }, duration: 15.minutes

  def perform(media_attachment_id)
    media_attachment = MediaAttachment.find_by(id: media_attachment_id)
    return unless media_attachment
    return if media_attachment.thumbnail.attached?
    return unless media_attachment.video?

    thumbnail_io = generate_thumbnail(media_attachment)
    return unless thumbnail_io

    blob = create_storage_blob(
      io: thumbnail_io,
      filename: "thumb_#{media_attachment_id}.jpg",
      content_type: 'image/jpeg',
      folder: 'thumb'
    )
    media_attachment.thumbnail.attach(blob)
    media_attachment.fill_placeholder_blurhash { BlurhashGenerator.from_buffer(thumbnail_io.string) }
  rescue StandardError => e
    Rails.logger.error "Failed to generate video thumbnail for #{media_attachment_id}: #{e.class}: #{e.message}"
  end

  private

  # サムネイルは、取り込んだ動画のファイルから作る。他サーバの動画のURLはffmpegに渡さない。
  # ffmpegは転送やプレイリストの中のURLを自分でたどるので、内部のアドレスにも届いてしまう。
  # 取り込む前の他サーバの動画は、RemoteMediaDownloadJobが取り込んだ後にこのジョブを積み直す
  def generate_thumbnail(media_attachment)
    if media_attachment.file.attached?
      extract_frame_from_local_video(media_attachment)
    elsif MediaAttachment.bluesky_video_url?(media_attachment.remote_url)
      fetch_bluesky_thumbnail(media_attachment.remote_url)
    end
  end

  def extract_frame_from_local_video(media_attachment)
    # 動画をメモリに載せず、一時ファイルへ落としてから渡す
    media_attachment.file.open { |input_file| extract_frame_with_ffmpeg(input_file.path) }
  end

  def extract_frame_with_ffmpeg(input_path)
    output_file = Tempfile.new(['thumbnail', '.jpg'])
    output_file.close

    if VideoFrameExtractor.extract(input_path, output_file.path)
      StringIO.new(File.binread(output_file.path))
    else
      # 動画が壊れている・読めない形式など、ファイルの側の事情
      Rails.logger.warn "FFmpeg thumbnail extraction failed: #{input_path}"
      nil
    end
  ensure
    output_file&.unlink
  end

  def fetch_bluesky_thumbnail(url)
    uri = URI.parse(url)
    params = URI.decode_www_form(uri.query || '').to_h
    did = params['did']
    cid = params['cid']
    return nil unless did.present? && cid.present?

    thumbnail_url = "https://video.bsky.app/watch/#{CGI.escape(did)}/#{CGI.escape(cid)}/thumbnail.jpg"
    response = ssrf_safe_get(thumbnail_url, timeout: 10, max_body_size: MAX_THUMBNAIL_SIZE)

    return nil unless response&.success? && response.body.present?

    StringIO.new(response.body)
  rescue StandardError => e
    Rails.logger.warn "Failed to fetch Bluesky video thumbnail: #{e.message}"
    nil
  end
end
