# frozen_string_literal: true

require 'rails_helper'
require Rails.root.join('spec/support/upload_media_helpers')

RSpec.describe UploadedMediaSanitizer do
  include UploadMediaHelpers

  let(:dir) { Dir.mktmpdir }
  let(:results) { [] }

  after do
    results.each { |result| result.tempfile.unlink }
    FileUtils.remove_entry(dir)
  end

  def sanitize(path, content_type)
    described_class.sanitize(path, content_type).tap { |result| results << result if result }
  end

  describe 'images' do
    { 'image/jpeg' => '.jpg', 'image/png' => '.png', 'image/webp' => '.webp' }.each do |content_type, extension|
      it "rotates a #{content_type} upload upright and removes its metadata" do
        source = write_tagged_image(File.join(dir, "photo#{extension}"))
        expect(File.binread(source)).to include(UploadMediaHelpers::CAMERA_NAME)

        result = sanitize(source, content_type)
        image = Vips::Image.new_from_file(result.path)

        expect(result).to have_attributes(content_type: content_type, extension: extension)
        expect([image.width, image.height]).to eq([30, 80])
        expect(image.get_fields.grep(/exif|xmp|orientation|iptc/)).to be_empty
        expect(File.binread(result.path)).not_to include(UploadMediaHelpers::CAMERA_NAME)
        # 元の左端(赤)が上に、右端(青)が下に来る
        expect(image.getpoint(15, 5).first).to be > 150
        expect(image.getpoint(15, 75).last).to be > 150
      end
    end

    it 'shrinks an image above the pixel limit and keeps its aspect ratio' do
      stub_const("#{described_class}::MAX_IMAGE_PIXELS", 20_000)
      source = File.join(dir, 'large.png')
      Vips::Image.black(400, 200).copy(interpretation: :srgb).write_to_file(source)

      image = Vips::Image.new_from_file(sanitize(source, 'image/png').path)

      expect(image.width * image.height).to be <= 20_000
      expect(image.width).to eq(image.height * 2)
    end

    it 'keeps the size of an image within the pixel limit' do
      source = File.join(dir, 'small.png')
      Vips::Image.black(400, 200).copy(interpretation: :srgb).write_to_file(source)

      image = Vips::Image.new_from_file(sanitize(source, 'image/png').path)

      expect([image.width, image.height]).to eq([400, 200])
    end

    it 'converts HEIF family images to JPEG' do
      skip 'ffmpeg not available' unless ffmpeg_available?
      source = File.join(dir, 'photo.avif')
      skip 'AV1 encoder not available' unless run_ffmpeg('-f', 'lavfi', '-i', 'color=c=red:s=64x48', '-frames:v', '1',
                                                         '-c:v', 'libaom-av1', '-still-picture', '1', '-y', source)

      result = sanitize(source, 'image/avif')
      image = Vips::Image.new_from_file(result.path)

      expect(result).to have_attributes(content_type: 'image/jpeg', extension: '.jpg')
      expect(image.get('vips-loader')).to eq('jpegload')
      expect([image.width, image.height]).to eq([64, 48])
    end

    it 'leaves animated images as they are' do
      skip 'ffmpeg not available' unless ffmpeg_available?
      webp = File.join(dir, 'anim.webp')
      apng = File.join(dir, 'anim.png')
      skip 'animated encoders not available' unless
        run_ffmpeg('-f', 'lavfi', '-i', 'testsrc=s=32x32:d=1:r=5', '-loop', '0', '-y', webp) &&
        run_ffmpeg('-f', 'lavfi', '-i', 'testsrc=s=32x32:d=1:r=5', '-f', 'apng', '-plays', '0', '-y', apng)

      expect(sanitize(webp, 'image/webp')).to be_nil
      expect(sanitize(apng, 'image/png')).to be_nil
      expect(sanitize(webp, 'image/gif')).to be_nil
    end

    it 'raises instead of passing through a file it cannot read' do
      source = File.join(dir, 'broken.jpg')
      File.write(source, 'not an image')

      expect { sanitize(source, 'image/jpeg') }.to raise_error(described_class::Error, 'Failed to process image')
    end
  end

  describe 'videos' do
    before { skip 'ffmpeg not available' unless ffmpeg_available? }

    it 'removes the container and stream metadata without re-encoding and keeps the rotation' do
      source = File.join(dir, 'clip.mov')
      expect(write_tagged_video(source)).to be(true)
      before_info = probe_video(source)
      expect(before_info.dig('format', 'tags').to_s).to include('Secret Title', '35.0000')
      expect(before_info['streams'].first['tags']).to include('creation_time' => a_string_starting_with('2020-01-01'),
                                                              'handler_name' => UploadMediaHelpers::VIDEO_HANDLER)

      result = sanitize(source, 'video/quicktime')
      after_info = probe_video(result.path)
      stream = after_info['streams'].find { |s| s['codec_type'] == 'video' }

      expect(result).to have_attributes(content_type: 'video/quicktime', extension: '.mov')
      expect(after_info.dig('format', 'tags').to_s).not_to include('Secret Title')
      expect(File.binread(result.path)).not_to include('35.0000')
      expect(stream['tags'].to_h).not_to have_key('creation_time')
      expect(File.binread(result.path)).not_to include(UploadMediaHelpers::VIDEO_HANDLER)
      expect(stream['codec_name']).to eq('h264')
      expect(stream['side_data_list'].filter_map { |data| data['rotation'] }.map(&:abs)).to eq([90])
      expect(stream['nb_frames']).to eq(before_info['streams'].first['nb_frames'])
    end

    it 'raises instead of passing through a file it cannot read' do
      source = File.join(dir, 'broken.mp4')
      File.write(source, 'not a video')

      expect { sanitize(source, 'video/mp4') }.to raise_error(described_class::Error, 'Failed to process video')
    end
  end

  it 'leaves audio as it is' do
    expect(sanitize(File.join(dir, 'sound.mp3'), 'audio/mpeg')).to be_nil
  end
end
