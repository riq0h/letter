# frozen_string_literal: true

require 'vips'
require 'open3'

# アップロードの検査に使う画像・動画を、その場で作る
module UploadMediaHelpers
  CAMERA_NAME = 'Example Camera'
  VIDEO_LOCATION = '+35.0000+139.0000/'

  # 左が赤・右が青の横長の画像に、EXIFの向き(右に90度回して表示)・機器名・位置情報・XMPを付ける
  def tagged_image(width: 80, height: 30)
    half = width / 2
    red = Vips::Image.black(half, height).new_from_image([220, 30, 30])
    blue = Vips::Image.black(half, height).new_from_image([30, 30, 220])
    red.join(blue, :horizontal).copy(interpretation: :srgb).mutate do |mutable|
      mutable.set_type!(GObject::GINT_TYPE, 'orientation', 6)
      mutable.set_type!(GObject::GSTR_TYPE, 'exif-ifd0-Make', CAMERA_NAME)
      mutable.set_type!(GObject::GSTR_TYPE, 'exif-ifd3-GPSLatitude', '35/1 0/1 0/1')
      mutable.set_type!(GObject::GSTR_TYPE, 'exif-ifd3-GPSLatitudeRef', 'N')
      mutable.set_type!(Vips::BLOB_TYPE, 'xmp-data', "<x:xmpmeta xmlns:x=\"adobe:ns:meta/\">#{CAMERA_NAME}</x:xmpmeta>")
    end
  end

  def write_tagged_image(path)
    tagged_image.write_to_file(path.to_s)
    path.to_s
  end

  def ffmpeg_available?
    system('ffmpeg', '-version', out: File::NULL, err: File::NULL)
  end

  def run_ffmpeg(*)
    system('ffmpeg', '-nostdin', '-v', 'error', *, out: File::NULL, err: File::NULL)
  end

  VIDEO_CREATED_AT = '2020-01-01T00:00:00Z'

  VIDEO_HANDLER = 'Example Handler'

  # 題名・位置情報・作成日時をファイル全体のメタデータに、作成日時とハンドラ名を映像のストリームに持ち、
  # 90度回して再生される動画。movの各ストリームの作成日時は、ファイル全体の作成日時から書かれる
  def write_tagged_video(path)
    plain = "#{path}.plain.mp4"
    run_ffmpeg('-f', 'lavfi', '-i', 'color=c=red:s=64x48:d=1', '-pix_fmt', 'yuv420p', '-y', plain) &&
      run_ffmpeg('-display_rotation', '90', '-i', plain, '-c', 'copy', '-metadata', 'title=Secret Title',
                 '-metadata', "location=#{VIDEO_LOCATION}",
                 '-metadata', "creation_time=#{VIDEO_CREATED_AT}",
                 '-metadata:s:v', "handler_name=#{VIDEO_HANDLER}", '-y', path.to_s)
  ensure
    FileUtils.rm_f(plain)
  end

  def probe_video(path)
    stdout, = Open3.capture2('ffprobe', '-v', 'error', '-show_format', '-show_streams', '-of', 'json', path.to_s)
    JSON.parse(stdout)
  end

  def upload_of(path, content_type, filename: File.basename(path.to_s))
    ActionDispatch::Http::UploadedFile.new(filename: filename, type: content_type, tempfile: File.open(path.to_s, 'rb'))
  end
end
