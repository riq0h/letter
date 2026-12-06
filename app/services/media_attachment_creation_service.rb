# frozen_string_literal: true

class MediaAttachmentCreationService
  include BlobStorage

  # focus: 注目点(Mastodon APIの "x,y")。読み取れなければ付けない
  def initialize(user:, description: nil, focus: nil, processing_status: nil)
    @user = user
    @description = description
    @focus = focus
    @processing_status = processing_status
  end

  # 受け付ける形式と大きさの上限は、MediaAttachmentモデルの検証と同じものを使う
  ALLOWED_MIME_TYPES = MediaAttachment::UPLOADABLE_MIME_TYPES

  # 画像と動画は、メタデータを取り除いて書き出し直したファイルを保存する。
  # 幅・高さ・blurhashは、保存するファイル(回転を済ませたもの)から求める
  def create_from_file(file)
    validate_file!(file)
    file_info = extract_file_info(file)

    with_source_file(file) do |source_path|
      metadata = nil
      sanitized = UploadedMediaSanitizer.sanitize(source_path, file_info[:content_type])
      file_info = sanitized_file_info(file_info, sanitized) if sanitized
      stored_path = sanitized ? sanitized.path : source_path
      metadata = extract_file_metadata(stored_path, file_info[:media_type])

      File.open(stored_path, 'rb') { |io| build_media_attachment_with_active_storage(io, file_info, metadata) }
    ensure
      sanitized&.tempfile&.unlink
      # 本体の保存に失敗すると、サムネイルの添付まで進まない。切り出したファイルはここで消す
      FileUtils.rm_f(metadata[:thumbnail_path]) if metadata && metadata[:thumbnail_path]
    end
  end

  private

  attr_reader :user, :description, :focus, :processing_status

  def validate_file!(file)
    # マジックバイトによるMIMEタイプ検出
    detected_type = Marcel::MimeType.for(file)
    file.rewind

    # マジックバイトで検出できない場合はクライアント提供のcontent_typeにフォールバック
    effective_type = if detected_type == 'application/octet-stream'
                       file.content_type || detected_type
                     else
                       detected_type
                     end

    raise ArgumentError, "File type not allowed: #{effective_type}" unless ALLOWED_MIME_TYPES.include?(effective_type)

    # ファイルサイズ制限
    max_size = MediaAttachment.max_size_for(MediaTypeDetector.determine(effective_type))
    return unless file.size > max_size

    raise ArgumentError, "File too large: #{file.size} bytes (max: #{max_size} bytes)"
  end

  def extract_file_info(file)
    filename = File.basename(file.original_filename.tr("\x00", '')).gsub(/[^\w.-]/, '_')
    # マジックバイトベースのMIMEタイプ検出を優先
    content_type = Marcel::MimeType.for(file)
    file.rewind
    # 検出できなかった場合のフォールバック
    content_type = file.content_type || detect_content_type(filename) if content_type == 'application/octet-stream'
    {
      filename: filename,
      content_type: content_type,
      file_size: file.size,
      media_type: determine_media_type(content_type, filename)
    }
  end

  def build_media_attachment_with_active_storage(file, file_info, metadata)
    media_attachment = create_media_attachment_record_with_active_storage(file, file_info, metadata)
    media_attachment.save!
    media_attachment
  end

  # 解析の結果は、寸法とblurhashを列に、サムネイルを添付に入れる。metadata列には入れない
  # (metadata列は注目点のように、ファイルからは分からない値のためのもの)
  def create_media_attachment_record_with_active_storage(file, file_info, metadata)
    attrs = {
      file_name: file_info[:filename],
      content_type: file_info[:content_type],
      file_size: file_info[:file_size],
      media_type: file_info[:media_type],
      width: metadata[:width],
      height: metadata[:height],
      blurhash: metadata[:blurhash],
      description: description,
      processed: true
    }

    # V2では processing_status を追加
    attrs[:processing_status] = processing_status if processing_status

    media_attachment = user.media_attachments.build(attrs)
    media_attachment.focus = focus

    # S3が有効な場合はimg/フォルダに格納
    blob = create_storage_blob(io: file, filename: file_info[:filename], content_type: file_info[:content_type], folder: 'img')
    media_attachment.file.attach(blob)

    # 動画の場合はサムネイルもActive Storageに保存
    attach_video_thumbnail(media_attachment, metadata[:thumbnail_path])

    media_attachment
  end

  def attach_video_thumbnail(media_attachment, thumbnail_path)
    return unless thumbnail_path && File.exist?(thumbnail_path) && File.size(thumbnail_path).positive?

    thumb_io = File.open(thumbnail_path, 'rb')
    thumb_blob = create_storage_blob(
      io: thumb_io,
      filename: "thumb_#{File.basename(thumbnail_path)}",
      content_type: 'image/jpeg',
      folder: 'thumb'
    )
    media_attachment.thumbnail.attach(thumb_blob)
  ensure
    thumb_io&.close
    FileUtils.rm_f(thumbnail_path) if thumbnail_path
  end

  def determine_media_type(content_type, filename)
    MediaTypeDetector.determine(content_type, filename)
  end

  def detect_content_type(filename)
    ContentType.from_filename(filename).to_s
  end

  # アップロードされたファイルのパスをブロックに渡す。パスを持たない入力は一時ファイルに写す
  def with_source_file(file)
    return yield(file.path) if file.respond_to?(:path) && file.path.present? && File.exist?(file.path)

    temp_file = Tempfile.new(['upload', File.extname(file.original_filename.to_s)], binmode: true)
    IO.copy_stream(file, temp_file)
    temp_file.close
    file.rewind
    yield(temp_file.path)
  ensure
    temp_file&.close!
  end

  # 書き出し直した後の形式・大きさ・拡張子に合わせる
  def sanitized_file_info(file_info, sanitized)
    filename = file_info[:filename]
    same_type = ContentType.from_filename(filename).to_s == sanitized.content_type
    filename = "#{File.basename(filename, '.*')}#{sanitized.extension}" unless same_type

    file_info.merge(filename: filename, content_type: sanitized.content_type, file_size: File.size(sanitized.path))
  end

  def extract_file_metadata(path, media_type)
    case media_type
    when 'image'
      extract_image_metadata(path)
    when 'video'
      extract_video_metadata(path)
    else
      {}
    end
  end

  def extract_image_metadata(path)
    require 'vips'

    image = Vips::Image.new_from_file(path.to_s)

    {
      width: image.width,
      height: image.height,
      blurhash: generate_blurhash_from_vips(image)
    }
  rescue StandardError => e
    Rails.logger.warn "Failed to extract image metadata with libvips: #{e.message}"
    {}
  end

  def extract_video_metadata(path)
    require 'open3'

    extract_video_info_with_ffprobe(path.to_s)
  rescue StandardError => e
    Rails.logger.warn "Failed to extract video metadata: #{e.message}"
    {}
  end

  def extract_video_info_with_ffprobe(file_path)
    cmd = ['ffprobe', '-v', 'quiet', '-print_format', 'json', '-show_streams', '-show_format', file_path]
    stdout, stderr, status = Open3.capture3(*cmd)

    if status.success?
      parse_video_info(stdout, file_path)
    else
      Rails.logger.warn "Failed to extract video metadata with ffprobe: #{stderr}"
      {}
    end
  end

  # 寸法が分からないときは、幅・高さを空(nil)のままにする(0は寸法として保存しない)
  def parse_video_info(json_output, file_path)
    require 'json'

    info = JSON.parse(json_output)
    video_stream = info['streams'].find { |stream| stream['codec_type'] == 'video' }

    return {} unless video_stream

    width = dimension(video_stream['width'])
    height = dimension(video_stream['height'])
    # スマートフォンの縦動画は、横長の映像に回転の情報を付けて記録される。再生される向きの幅と高さにする
    # (Mastodonの VideoMetadataExtractor と同じ)。サムネイルはffmpegが回転させて切り出すので、向きがそろう
    width, height = height, width if rotated_sideways?(video_stream)
    duration = Float(info.dig('format', 'duration') || video_stream['duration'], exception: false)
    blurhash, thumbnail_path = extract_blurhash_and_thumbnail(file_path, duration)

    { width: width, height: height, blurhash: blurhash, thumbnail_path: thumbnail_path }
  end

  def dimension(value)
    number = value.to_i
    number.positive? ? number : nil
  end

  # 回転が90度か270度なら、幅と高さが入れ替わって再生される。FFmpeg 7はside_data_listに、
  # それより古いFFmpegはtagsのrotateに回転の角度を出す
  def rotated_sideways?(video_stream)
    rotations = Array(video_stream['side_data_list']).filter_map { |data| data['rotation'] }
    rotations << video_stream.dig('tags', 'rotate')
    rotations.compact.any? { |rotation| rotation.to_i.abs % 180 == 90 }
  end

  def extract_blurhash_and_thumbnail(file_path, duration = nil)
    require 'vips'

    # サムネイルは添付するまで残す。Tempfile.new のファイルは、オブジェクトがGCで回収されると消えるので、
    # 自動では消えない Tempfile.create で作り、添付した後(attach_video_thumbnail)と、切り出しや保存に失敗したときに消す
    thumb_file = Tempfile.create(['thumb', '.jpg'])
    thumb_file.close

    if VideoFrameExtractor.extract(file_path, thumb_file.path, duration: duration)
      image = Vips::Image.new_from_file(thumb_file.path)
      blurhash = generate_blurhash_from_vips(image)
      [blurhash, thumb_file.path]
    else
      FileUtils.rm_f(thumb_file.path)
      [nil, nil]
    end
  rescue StandardError => e
    Rails.logger.warn "Failed to extract video thumbnail: #{e.message}"
    FileUtils.rm_f(thumb_file.path) if thumb_file
    [nil, nil]
  end

  def generate_blurhash_from_vips(image)
    BlurhashGenerator.from_vips(image)
  rescue StandardError => e
    Rails.logger.warn "Failed to generate blurhash with libvips: #{e.message}"
    BlurhashGenerator::PLACEHOLDER
  end
end
