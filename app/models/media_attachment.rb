# frozen_string_literal: true

class MediaAttachment < ApplicationRecord
  include RemoteLocalHelper
  include SsrfProtection
  include MediaProxyAddressable

  # === 定数 ===
  MEDIA_TYPES = %w[image video audio document].freeze
  IMAGE_FORMATS = %w[jpeg jpg png gif webp avif heic heif].freeze
  VIDEO_FORMATS = %w[mp4 webm mov avi].freeze
  AUDIO_FORMATS = %w[mp3 ogg wav flac m4a].freeze
  DOCUMENT_FORMATS = %w[pdf txt doc docx].freeze

  # 画像・動画・音声として扱う形式(MIMEタイプ)。アップロードで受け付ける形式も、他サーバの添付を
  # どの種類として扱うかも、この一覧で決める。動画と音声は、Mastodonの VIDEO_MIME_TYPES・AUDIO_MIME_TYPES と同じ
  # (Mastodonが音声に含めている video/x-ms-asf は除く)。audio/opus は Opus の音声の名前で、ファイルの判定が
  # この名前になったときも受け付けるために足している(Mastodonは Opus を audio/ogg として受け付ける)
  IMAGE_MIME_TYPES = %w[image/jpeg image/png image/gif image/webp image/heic image/heif image/avif].freeze
  VIDEO_MIME_TYPES = %w[video/mp4 video/webm video/quicktime video/ogg].freeze
  AUDIO_MIME_TYPES = %w[
    audio/wave audio/wav audio/x-wav audio/x-pn-wave audio/vnd.wave audio/ogg audio/vorbis audio/mpeg audio/mp3
    audio/webm audio/flac audio/aac audio/m4a audio/x-m4a audio/mp4 audio/3gpp audio/opus
  ].freeze
  UPLOADABLE_MIME_TYPES = (IMAGE_MIME_TYPES + VIDEO_MIME_TYPES + AUDIO_MIME_TYPES).freeze
  # 他サーバの添付でだけ受け付ける書き方(正式でない名前と、アップロードでは受け付けない形式)
  REMOTE_ONLY_MIME_TYPES = {
    'image' => %w[image/jpg],
    'video' => %w[video/mov video/avi video/x-msvideo],
    'audio' => %w[audio/x-flac]
  }.freeze
  SUPPORTED_MIME_TYPES = {
    'image' => (IMAGE_MIME_TYPES + REMOTE_ONLY_MIME_TYPES['image']).freeze,
    'video' => (VIDEO_MIME_TYPES + REMOTE_ONLY_MIME_TYPES['video']).freeze,
    'audio' => (AUDIO_MIME_TYPES + REMOTE_ONLY_MIME_TYPES['audio']).freeze
  }.freeze

  MAX_IMAGE_SIZE = 50.megabytes
  MAX_VIDEO_SIZE = 500.megabytes
  MAX_AUDIO_SIZE = 250.megabytes
  MAX_DOCUMENT_SIZE = 100.megabytes

  # 浮動小数点比較用の許容範囲
  FLOAT_TOLERANCE = 0.01

  # 新しい投稿に載せられない添付が指定された(MastodonのPostStatusService#validate_media!が上げる
  # Mastodon::ValidationErrorに当たる)
  class Unattachable < StandardError; end

  # 新しい投稿(予約投稿を含む)に載せる添付を、指定された順に返す。載せられるのは、まだどの投稿にも
  # 付いていない、処理の終わった自分の添付だけ。そうでないものがあれば、理由を添えてUnattachableを上げる
  # (MastodonのPostStatusService#validate_media!と同じ)
  def self.for_new_status!(actor, media_ids)
    ids = Array(media_ids).map(&:to_s).compact_blank.uniq
    return [] if ids.empty?

    found = actor.media_attachments.unattached.where(id: ids).index_by { |media| media.id.to_s }
    missing_ids = ids - found.keys
    raise Unattachable, "Media #{missing_ids.join(', ')} not found or already attached to another post" if missing_ids.any?

    media = found.values_at(*ids)
    raise Unattachable, 'Cannot attach files that have not finished processing. Try again in a moment!' unless media.all?(&:processed?)

    media
  end

  # その種類のファイルの大きさの上限
  def self.max_size_for(media_type)
    case media_type
    when 'image' then MAX_IMAGE_SIZE
    when 'video' then MAX_VIDEO_SIZE
    when 'audio' then MAX_AUDIO_SIZE
    else MAX_DOCUMENT_SIZE
    end
  end

  # === バリデーション ===
  validates :media_type, presence: true, inclusion: { in: MEDIA_TYPES }
  validates :remote_url, presence: true, unless: :local_file?
  validates :file_size, presence: true, numericality: { greater_than: 0 }
  validates :content_type, presence: true
  validates :file_name, presence: true

  validate :validate_file_size_by_type
  validate :validate_mime_type_by_media_type

  # === アソシエーション ===
  belongs_to :actor, inverse_of: :media_attachments
  belongs_to :object, optional: true, inverse_of: :media_attachments, class_name: 'ActivityPubObject', primary_key: :id

  # Active Storage統合
  has_one_attached :file
  has_one_attached :thumbnail

  # カスタムアップロードメソッド（フォルダ構造対応）
  def attach_file_with_folder(io:, filename:, content_type:)
    attach_to_storage(file, io: io, filename: filename, content_type: content_type, folder: 'img')
  end

  def attach_thumbnail_with_folder(io:, filename:, content_type: 'image/jpeg')
    attach_to_storage(thumbnail, io: io, filename: filename, content_type: content_type, folder: 'thumb')
  end

  # === スコープ ===
  scope :images, -> { where(media_type: 'image') }
  scope :videos, -> { where(media_type: 'video') }
  scope :audio, -> { where(media_type: 'audio') }
  scope :documents, -> { where(media_type: 'document') }
  scope :attached, -> { where.not(object_id: nil) }
  scope :unattached, -> { where(object_id: nil) }
  scope :recent, -> { order(created_at: :desc) }

  # === コールバック ===
  before_validation :set_defaults, on: :create
  before_validation :extract_metadata
  before_validation :keep_unsupported_remote_media_as_file
  after_commit :enqueue_thumbnail_generation, on: :create

  # === 判定メソッド ===

  # Blueskyの動画(ブリッジ経由)。サムネイルを決まったホスト(video.bsky.app)から取れる
  def self.bluesky_video_url?(url)
    url.to_s.include?('bsky.network/xrpc/')
  end

  def image?
    media_type == 'image'
  end

  def video?
    media_type == 'video'
  end

  def audio?
    media_type == 'audio'
  end

  def document?
    media_type == 'document'
  end

  # 形式が、そのメディアの種類として扱えるものか
  def supported_format?
    mime_type = content_type.to_s.split(';').first.to_s.strip.downcase
    supported = SUPPORTED_MIME_TYPES[media_type]
    return supported.include?(mime_type) if supported

    DOCUMENT_FORMATS.include?(mime_type.split('/').last.to_s)
  end

  # blurhashが単色の代替値のまま(相手サーバが送ってこなかった場合など)なら、
  # ブロックで計算した値に置き換える
  def fill_placeholder_blurhash
    return if blurhash.present? && blurhash != BlurhashGenerator::PLACEHOLDER

    computed = yield
    update_column(:blurhash, computed) if computed.present?
  end

  def attached?
    object_id.present?
  end

  delegate :local?, to: :actor

  # 注目点。Mastodon APIの "x,y" と、ActivityPubの focalPoint の [x, y](それぞれ-1.0〜1.0)を受け取り、
  # metadataのfocus_x/focus_yに持つ。空の値は無視し、今の注目点のまま残す(Mastodonと同じ)。読み取れない値も無視する
  def focus=(value)
    x, y = (value.is_a?(Array) ? value : value.to_s.split(',', 2)).map { |part| Float(part, exception: false) }
    return if x.nil? || y.nil?

    current = metadata.is_a?(String) ? JSON.parse(metadata) : metadata.to_h
    self.metadata = current.merge('focus_x' => x.clamp(-1.0, 1.0), 'focus_y' => y.clamp(-1.0, 1.0)).to_json
  rescue JSON::ParserError
    self.metadata = { 'focus_x' => x.clamp(-1.0, 1.0), 'focus_y' => y.clamp(-1.0, 1.0) }.to_json
  end

  # === 表示用メソッド ===

  def display_name
    file_name.presence || 'Untitled'
  end

  def file_extension
    return '' if file_name.blank?

    File.extname(file_name).downcase.delete('.')
  end

  def human_file_size
    return '0 B' if file_size.zero?

    units = %w[B KB MB GB TB]
    size = file_size.to_f
    unit_index = 0

    while size >= 1024 && unit_index < units.length - 1
      size /= 1024
      unit_index += 1
    end

    "#{size.round(1)} #{units[unit_index]}"
  end

  def preview_url
    if thumbnail.attached?
      storage_url_for(thumbnail)
    elsif file.attached? && image?
      storage_url_for(file)
    elsif image? && remote_url.present?
      remote_url
    end
  end

  # Active Storageファイルまたはリモートファイルの公開URL
  def url
    if file.attached?
      storage_url_for(file)
    else
      remote_url
    end
  end

  # ローカルファイルかどうかの判定
  def local_file?
    file.attached?
  end

  def aspect_ratio
    return nil unless width.present? && height.present? && height.positive?

    (width.to_f / height).round(2)
  end

  def landscape?
    return false unless aspect_ratio

    aspect_ratio > 1.0
  end

  def portrait?
    return false unless aspect_ratio

    aspect_ratio < 1.0
  end

  def square?
    return false unless aspect_ratio

    # 浮動小数点の安全な比較
    (aspect_ratio - 1.0).abs < FLOAT_TOLERANCE
  end

  # === ActivityPub関連メソッド ===

  def activitypub_document
    {
      type: 'Document',
      mediaType: content_type,
      url: url, # Active StorageのURLまたはremote_urlを使用
      name: description.presence || display_name,
      width: width,
      height: height
    }.tap do |doc|
      doc[:summary] = description if description.present?
    end
  end

  private

  def attach_to_storage(attachment, io:, filename:, content_type:, folder:)
    if ENV['S3_ENABLED'] == 'true'
      custom_key = "#{folder}/#{SecureRandom.hex(16)}"
      blob = ActiveStorage::Blob.create_and_upload!(
        io: io,
        filename: filename,
        content_type: content_type,
        service_name: :cloudflare_r2,
        key: custom_key
      )
      attachment.attach(blob)
    else
      attachment.attach(io: io, filename: filename, content_type: content_type)
    end
  end

  def storage_url_for(attachment)
    return nil unless attachment.attached?

    if ENV['S3_ENABLED'] == 'true' && ENV['S3_ALIAS_HOST'].present?
      "https://#{ENV.fetch('S3_ALIAS_HOST', nil)}/#{attachment.blob.key}"
    else
      Rails.application.routes.url_helpers.url_for(attachment)
    end
  end

  # 他サーバの動画のサムネイルは、ファイルを取り込んでから作る(RemoteMediaDownloadJobが積み直す)。
  # Blueskyの動画は、取り込む前でもサムネイルを取れる
  def enqueue_thumbnail_generation
    return unless video? && !thumbnail.attached?
    return unless file.attached? || self.class.bluesky_video_url?(remote_url)

    GenerateVideoThumbnailJob.perform_later(id)
  end

  # ローカルストレージのファイルパス（MediaController用）
  def storage_path
    return nil unless file.attached?

    # Active Storageのblobキーを使用してファイルパスを生成
    # ローカルストレージサービス使用時のパス形式: xx/xx/xxxxxxxxxxxxxxxxxxxx
    blob_key = file.blob.key
    "#{blob_key[0, 2]}/#{blob_key[2, 2]}/#{blob_key}"
  end

  def set_defaults
    self.processed = false if processed.nil?
    self.blurhash ||= generate_placeholder_blurhash
  end

  def extract_metadata
    # Active Storageファイルがアタッチされている場合
    if file.attached?
      extract_metadata_from_file
    elsif remote_url.present? && !processed?
      extract_metadata_from_remote_url
    end
  end

  def extract_metadata_from_file
    return unless file.attached?

    set_basic_file_attributes
    detect_media_type_from_filename if media_type.blank?
    mark_as_processed
  end

  def set_basic_file_attributes
    self.file_name ||= file.filename.to_s
    self.content_type ||= file.content_type
    self.file_size ||= file.byte_size
  end

  def mark_as_processed
    self.processed = true
  end

  def extract_metadata_from_remote_url
    # ファイル拡張子からmedia_typeを推測
    detect_media_type_from_filename if media_type.blank?

    # 基本的なメタデータ設定
    self.processed = true
  end

  def detect_media_type_from_filename
    ext = file_extension

    self.media_type = determine_media_type_by_extension(ext)
  end

  def determine_media_type_by_extension(ext)
    return 'image' if IMAGE_FORMATS.include?(ext)
    return 'video' if VIDEO_FORMATS.include?(ext)
    return 'audio' if AUDIO_FORMATS.include?(ext)
    return 'document' if DOCUMENT_FORMATS.include?(ext)

    'document'
  end

  def validate_file_size_by_type
    max_size = self.class.max_size_for(media_type)

    return unless file_size > max_size

    errors.add(:file_size, "is too large for #{media_type} files (max: #{max_size / 1.megabyte}MB)")
  end

  # 相手サーバの添付は、扱えない形式でも捨てずにファイルとして残す(Mastodonが種類不明の添付として残すのと同じ)。
  # ダウンロードはせず、元のURLへのリンクとして表示する
  def keep_unsupported_remote_media_as_file
    return if remote_url.blank? || content_type.blank? || supported_format?

    self.media_type = 'document'
  end

  # 形式の検査はアップロードされたファイルだけに行う。相手サーバの添付は上で振り分け済み
  def validate_mime_type_by_media_type
    return if remote_url.present? || supported_format?

    errors.add(:content_type, "#{content_type} is not supported for #{media_type} files")
  end

  def generate_placeholder_blurhash
    BlurhashGenerator::PLACEHOLDER
  end
end
