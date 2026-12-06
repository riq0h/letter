# frozen_string_literal: true

module ActivityPubMediaHandler
  extend ActiveSupport::Concern

  # 添付として取り込む種類。Mastodon標準の Document と、bsky.brid.gy の Image・Video
  MEDIA_ATTACHMENT_TYPES = %w[Document Image Video].freeze
  # 1つの投稿から取り込む添付の数の上限。超えた分は捨て、投稿は取り込む。Mastodonは4
  # (Status::MEDIA_ATTACHMENTS_LIMIT)。こちらの投稿に載せられる数(インスタンス情報の max_media_attachments)と同じにする
  MAX_REMOTE_ATTACHMENTS = 16
  # 添付の説明の長さの上限。Mastodonは10,000字(MediaAttachment::MAX_DESCRIPTION_HARD_LENGTH_LIMIT)。その2倍
  MAX_REMOTE_DESCRIPTION_LENGTH = 20_000

  private

  def handle_media_attachments(object, object_data)
    remote_media_entries(object_data).map(&:first).each { |attachment| create_media_attachment(object, attachment) }
  end

  # 文書の添付のうち取り込むもの(扱う種類で、http(s)のURLがあるもの)を、[添付, URL] の組で文書の順に、
  # 上限の数まで返す。URLの無い添付は数に入れない(MastodonのActivityPub::Activity::Create#process_attachments と同じ)。
  # unique: true なら、同じURLの添付を1つにまとめてから数える
  def remote_media_entries(object_data, unique: false)
    # 添付が1つだけのときに配列にしない実装がある(Mastodonの as_array と同じ受け取り方)
    entries = Array.wrap(object_data['attachment']).lazy.filter_map do |attachment|
      next unless media_attachment_data?(attachment)

      url = ActivityPubOrigin.http_url(attachment['url'])
      [attachment, url] if url
    end
    entries = entries.uniq(&:last) if unique
    entries.first(MAX_REMOTE_ATTACHMENTS)
  end

  def media_attachment_data?(attachment)
    attachment.is_a?(Hash) && MEDIA_ATTACHMENT_TYPES.include?(attachment['type'])
  end

  # 添付の説明。summary・name の順に空でないものを使い、前後の空白を除いて上限の長さまでにする
  # (MastodonのActivityPub::Parser::MediaAttachmentParser#description と同じ)
  def remote_media_description(attachment_data)
    text = %w[summary name].lazy.map { |key| RemoteObjectConversion.text_or_first_of_map(attachment_data, key) }
                           .find(&:present?)
    text&.strip&.slice(0, MAX_REMOTE_DESCRIPTION_LENGTH)
  end

  # 添付のblurhash。正しい形のもの(BlurhashGenerator.supported?)だけを使い、そうでなければnil。
  # nilなら単色の代替値で保存し、取り込んだファイルから計算した値に置き換える(MediaAttachment#fill_placeholder_blurhash)
  def remote_media_blurhash(attachment_data)
    blurhash = attachment_data['blurhash']
    blurhash if BlurhashGenerator.supported?(blurhash)
  end

  # 添付を作り、取り込みのジョブを積む
  def create_media_attachment(object, attachment_data)
    media = save_media_attachment(object, attachment_data)
    # リモートメディアを非同期でダウンロード・キャッシュ
    RemoteMediaDownloadJob.perform_later(media.id) if media&.supported_format?
    media
  end

  # 添付の記録だけを作って返す(取り込みのジョブは積まない)。作れなければnil
  def save_media_attachment(object, attachment_data)
    # 添付のURLは http(s) のものだけを使う(Mastodonと同じ)。Linkオブジェクトや配列なら href を取り出す
    url = ActivityPubOrigin.http_url(attachment_data['url'])
    if url.nil?
      Rails.logger.info "📎 Skipped an attachment without an http(s) URL on object #{object.id}"
      return
    end

    media_type = determine_media_type_from_attachment(attachment_data)
    file_name = extract_filename_from_url(url)

    media_attrs = build_media_attachment_attributes(object, attachment_data, url, media_type, file_name)
    media = MediaAttachment.create!(media_attrs)

    Rails.logger.info "📎 Media attachment created for object #{object.id}: #{url}"
    media
  rescue ActiveRecord::RecordInvalid => e
    Rails.logger.warn "⚠️ Failed to create media attachment: #{e.message}"
    nil
  end

  def build_media_attachment_attributes(object, attachment_data, url, media_type, file_name)
    # content_typeが空の場合、media_typeから推測
    content_type = attachment_data['mediaType']
    if content_type.blank? || content_type == ''
      content_type = case media_type
                     when 'video'
                       'video/mp4'
                     else
                       'image/jpeg' # image または不明な場合のデフォルト
                     end
    end

    {
      actor: object.actor,
      object: object,
      remote_url: url,
      content_type: content_type,
      media_type: media_type,
      file_name: file_name,
      file_size: 1,
      description: remote_media_description(attachment_data),
      width: attachment_data['width'],
      height: attachment_data['height'],
      blurhash: remote_media_blurhash(attachment_data),
      # 注目点(Mastodonの focalPoint。[x, y])
      focus: attachment_data['focalPoint']
    }
  end

  def extract_filename_from_url(url)
    UrlFilename.from_url(url).to_s
  end

  def determine_media_type_from_content_type(content_type)
    MediaTypeDetector.determine(content_type)
  end

  def determine_media_type_from_attachment(attachment_data)
    content_type = attachment_data['mediaType']

    # mediaTypeが有効な場合はそれを使用
    return determine_media_type_from_content_type(content_type) if content_type.present? && content_type != ''

    # mediaTypeが空の場合、typeフィールドから推測
    attachment_type = attachment_data['type']
    case attachment_type
    when 'Video'
      'video'
    when 'Document'
      # URLから拡張子を推測
      url = ActivityPubOrigin.http_url(attachment_data['url'])
      return 'video' if url&.match?(/\.(mp4|mov|webm|avi)$/i)

      'image' # 画像拡張子または不明な場合
    else
      'image' # Image または不明な場合は画像とする
    end
  end
end
