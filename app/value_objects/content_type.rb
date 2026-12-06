# frozen_string_literal: true

# ファイル名の拡張子からMIMEタイプを決め、MIMEタイプから拡張子を引くValueObject
class ContentType
  MIME_TYPES = {
    # 画像
    '.jpg' => 'image/jpeg',
    '.jpeg' => 'image/jpeg',
    '.png' => 'image/png',
    '.gif' => 'image/gif',
    '.webp' => 'image/webp',
    '.heic' => 'image/heic',
    '.heif' => 'image/heif',
    '.avif' => 'image/avif',

    # ビデオ
    '.mp4' => 'video/mp4',
    '.webm' => 'video/webm',
    '.mov' => 'video/quicktime',
    '.ogg' => 'video/ogg',
    '.ogv' => 'video/ogg',

    # オーディオ
    '.mp3' => 'audio/mpeg',
    '.oga' => 'audio/ogg',
    '.wav' => 'audio/wave',
    '.flac' => 'audio/flac',
    '.opus' => 'audio/opus',
    '.weba' => 'audio/webm',
    '.m4a' => 'audio/mp4'
  }.freeze

  # MIMEタイプ→拡張子の逆引きマッピング
  EXTENSION_FOR_MIME = {
    'image/jpeg' => 'jpg',
    'image/jpg' => 'jpg',
    'image/png' => 'png',
    'image/gif' => 'gif',
    'image/webp' => 'webp',
    'image/avif' => 'avif',
    'image/heic' => 'heic',
    'image/heif' => 'heif',
    'video/mp4' => 'mp4',
    'video/webm' => 'webm',
    'video/quicktime' => 'mov',
    'video/ogg' => 'ogv',
    'audio/mpeg' => 'mp3',
    'audio/ogg' => 'oga',
    'audio/wav' => 'wav',
    'audio/wave' => 'wav',
    'audio/flac' => 'flac',
    'audio/mp4' => 'm4a'
  }.freeze

  DEFAULT_MIME_TYPE = 'application/octet-stream'

  attr_reader :mime_type, :filename

  def initialize(mime_type, filename = nil)
    @mime_type = mime_type.to_s
    @filename = filename.to_s
    freeze
  end

  # ファイル名からContentTypeを作成
  def self.from_filename(filename)
    mime_type = detect_mime_type(filename)
    new(mime_type, filename)
  end

  # 文字列表現
  def to_s
    mime_type
  end

  # MIMEタイプから拡張子を取得（ドットなし）
  def self.extension_for(mime_type, fallback: 'bin')
    EXTENSION_FOR_MIME[mime_type] || fallback
  end

  class << self
    private

    def detect_mime_type(filename)
      return DEFAULT_MIME_TYPE if filename.blank?

      extension = File.extname(filename).downcase
      MIME_TYPES[extension] || DEFAULT_MIME_TYPE
    end
  end
end
