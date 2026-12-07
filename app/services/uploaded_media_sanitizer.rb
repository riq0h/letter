# frozen_string_literal: true

require 'open3'
require 'tempfile'

# アップロードされた画像・動画を、公開する前に書き出し直す。
# 画像はEXIFの向きに合わせて回転させ、ICCプロファイル以外のメタデータ(位置情報・機器の情報など)を
# 取り除く(Mastodonの Paperclip::LazyThumbnail と同じ)。HEIC・HEIF・AVIFはJPEGに変換する。
# 動画は映像と音声を再エンコードせずに詰め直し、ファイル全体のメタデータを取り除く
# (Mastodonの VIDEO_PASSTHROUGH_OPTIONS と同じ)
module UploadedMediaSanitizer
  class Error < StandardError; end

  Result = Struct.new(:tempfile, :content_type, :extension) do
    delegate :path, to: :tempfile
  end

  # 書き出す画像の画素数の上限。これを超える画像は縦横比を保って縮小する(instance APIの image_matrix_limit と同じ値)
  MAX_IMAGE_PIXELS = 16_777_216
  # 取り除かずに残すメタデータ(Mastodonの ALLOWED_FIELDS と同じ)。書き出すときもICCプロファイルだけを残す
  KEPT_FIELDS = %w[icc-profile-data].freeze
  # libvipsの VIPS_FOREIGN_KEEP_ICC。ruby-vipsはフラグを整数で受け取る
  KEEP_ICC = 8
  JPEG_OPTIONS = { Q: 90, interlace: true, background: [255, 255, 255] }.freeze

  # 元の形式 => [書き出す形式, 拡張子, 書き出しの指定]
  IMAGE_OUTPUTS = {
    'image/jpeg' => ['image/jpeg', '.jpg', JPEG_OPTIONS],
    'image/png' => ['image/png', '.png', {}],
    'image/webp' => ['image/webp', '.webp', { Q: 90 }],
    'image/heic' => ['image/jpeg', '.jpg', JPEG_OPTIONS],
    'image/heif' => ['image/jpeg', '.jpg', JPEG_OPTIONS],
    'image/avif' => ['image/jpeg', '.jpg', JPEG_OPTIONS]
  }.freeze

  # 元の形式 => [ffmpegの出力形式, 拡張子, 追加の指定]
  VIDEO_OUTPUTS = {
    'video/mp4' => ['mp4', '.mp4', ['-movflags', '+faststart']],
    'video/quicktime' => ['mov', '.mov', ['-movflags', '+faststart']],
    'video/webm' => ['webm', '.webm', []],
    'video/ogg' => ['ogg', '.ogv', []]
  }.freeze

  PNG_SIGNATURE = "\x89PNG\r\n\x1A\n".b.freeze

  module_function

  # 書き出し直したファイルをResultで返す。そのまま保存する形式(GIF・動く画像・音声など)はnil。
  # 書き出せなければErrorを投げる(元のファイルをメタデータごと公開しないため)
  def sanitize(path, content_type)
    if IMAGE_OUTPUTS.key?(content_type)
      sanitize_image(path, content_type)
    elsif VIDEO_OUTPUTS.key?(content_type)
      sanitize_video(path, content_type)
    end
  end

  def sanitize_image(path, content_type)
    require 'vips'

    output_type, extension, options = IMAGE_OUTPUTS.fetch(content_type)
    header = Vips::Image.new_from_file(path.to_s)
    # 書き出し直すと最初のコマだけになるので、動く画像はそのまま保存する
    return nil if output_type == content_type && animated?(header, path, content_type)

    width, height = target_size(header)
    image = without_metadata(Vips::Image.thumbnail(path.to_s, width, height: height, size: :down))

    output = Tempfile.new(['upload', extension], binmode: true)
    output.close
    image.write_to_file(output.path, keep: KEEP_ICC, **options)
    Result.new(output, output_type, extension)
  rescue Vips::Error => e
    output&.unlink
    Rails.logger.warn "Failed to process uploaded image: #{e.message.to_s.strip}"
    raise Error, 'Failed to process image'
  end

  def sanitize_video(path, content_type)
    format, extension, extra = VIDEO_OUTPUTS.fetch(content_type)
    output = Tempfile.new(['upload', extension], binmode: true)
    output.close

    cmd = ['ffmpeg', '-nostdin', '-v', 'error', '-i', path.to_s, '-map_metadata', '-1',
           '-c', 'copy', *extra, '-f', format, '-y', output.path]
    _, stderr, status = Open3.capture3(*cmd)
    return Result.new(output, content_type, extension) if status.success? && File.size?(output.path)

    output.unlink
    Rails.logger.warn "Failed to process uploaded video: #{stderr.to_s.lines.last(2).join.strip}"
    raise Error, 'Failed to process video'
  rescue SystemCallError => e
    output&.unlink
    Rails.logger.warn "Failed to process uploaded video: #{e.message}"
    raise Error, 'Failed to process video'
  end

  # ICCプロファイル以外のメタデータを外した画像を返す。書き出すときは keep: KEEP_ICC を付ける
  def without_metadata(image)
    image.mutate do |mutable|
      (mutable.get_fields - KEPT_FIELDS).each { |field| mutable.remove!(field) }
    end
  end

  # 回転した後の向きで、画素数の上限に収まる幅と高さを返す
  def target_size(header)
    width = header.width
    height = header.height
    width, height = height, width if sideways?(header)

    pixels = width * height
    return [width, height] if pixels <= MAX_IMAGE_PIXELS

    scale = Math.sqrt(MAX_IMAGE_PIXELS.to_f / pixels)
    [[(width * scale).floor, 1].max, [(height * scale).floor, 1].max]
  end

  # EXIFの向きが5〜8なら、表示するときに幅と高さが入れ替わる
  def sideways?(header)
    header.get_typeof('orientation') != 0 && header.get('orientation').to_i >= 5
  end

  def animated?(header, path, content_type)
    return true if header.get_typeof('n-pages') != 0 && header.get('n-pages').to_i > 1

    content_type == 'image/png' && animated_png?(path)
  end

  # APNGは、画像データ(IDAT)より前にacTLチャンクを持つ。libvipsは最初のコマしか読まない
  def animated_png?(path)
    File.open(path.to_s, 'rb') do |io|
      return false unless io.read(8) == PNG_SIGNATURE

      loop do
        chunk_header = io.read(8)
        return false if chunk_header.nil? || chunk_header.bytesize < 8

        length, type = chunk_header.unpack('Na4')
        return true if type == 'acTL'
        return false if %w[IDAT IEND].include?(type)

        io.seek(length + 4, IO::SEEK_CUR)
      end
    end
  end
end
