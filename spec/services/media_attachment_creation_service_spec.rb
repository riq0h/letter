# frozen_string_literal: true

require 'rails_helper'
require Rails.root.join('spec/support/upload_media_helpers')

RSpec.describe MediaAttachmentCreationService do
  include UploadMediaHelpers

  let(:user) { create(:actor) }
  let(:service) { described_class.new(user: user, description: 'Test media') }

  describe '#create_from_file' do
    context 'with image file' do
      let(:image_file) do
        fixture_file_upload(Rails.root.join('spec', 'fixtures', 'files', 'test_image.png'), 'image/png')
      end

      before do
        # テスト用画像ファイルが存在しない場合はスキップ
        skip 'Test image file not found' unless Rails.root.join('spec', 'fixtures', 'files', 'test_image.png').exist?
      end

      it 'creates media attachment with image metadata using libvips' do
        expect do
          media_attachment = service.create_from_file(image_file)

          expect(media_attachment).to be_persisted
          expect(media_attachment.media_type).to eq('image')
          expect(media_attachment.width).to be > 0
          expect(media_attachment.height).to be > 0
          expect(media_attachment.blurhash).to be_present
          expect(media_attachment.processed).to be true
        end.not_to raise_error
      end
    end

    context 'with video file' do
      let(:video_file) do
        fixture_file_upload(Rails.root.join('spec', 'fixtures', 'files', 'test_video.mp4'), 'video/mp4')
      end

      before do
        # テスト用動画ファイルが存在しない場合はスキップ
        skip 'Test video file not found' unless Rails.root.join('spec', 'fixtures', 'files', 'test_video.mp4').exist?
      end

      it 'creates media attachment with video metadata using libvips' do
        expect do
          media_attachment = service.create_from_file(video_file)

          expect(media_attachment).to be_persisted
          expect(media_attachment.media_type).to eq('video')
          expect(media_attachment.width).to be > 0
          expect(media_attachment.height).to be > 0
          expect(media_attachment.blurhash).to be_present
          expect(media_attachment.processed).to be true
        end.not_to raise_error
      end
    end

    context 'with uploaded file for metadata extraction' do
      let(:uploaded_file) do
        file_path = Rails.root.join('spec', 'fixtures', 'files', 'test_image.png')
        tempfile = Tempfile.new(['test_image', '.png'])
        tempfile.binmode
        tempfile.write(File.read(file_path))
        tempfile.rewind
        ActionDispatch::Http::UploadedFile.new(
          filename: 'test.png',
          type: 'image/png',
          tempfile: tempfile
        )
      end

      before do
        # テスト画像ファイルが存在する場合のみテスト実行
        skip 'Test image file not found' unless Rails.root.join('spec', 'fixtures', 'files', 'test_image.png').exist?
      end

      it 'extracts image metadata using libvips' do
        expect do
          media_attachment = service.create_from_file(uploaded_file)

          expect(media_attachment).to be_persisted
          expect(media_attachment.width).to be > 0
          expect(media_attachment.height).to be > 0
          expect(media_attachment.blurhash).to be_present
        end.not_to raise_error
      end
    end

    context 'when the image cannot be read' do
      let(:invalid_file) do
        tempfile = Tempfile.new('invalid.jpg')
        tempfile.write('invalid image data')
        tempfile.rewind
        ActionDispatch::Http::UploadedFile.new(
          filename: 'invalid.jpg',
          type: 'image/jpeg',
          tempfile: tempfile
        )
      end

      it 'rejects the upload instead of storing the file as it is' do
        expect do
          expect { service.create_from_file(invalid_file) }.to raise_error(UploadedMediaSanitizer::Error)
        end.not_to(change { [MediaAttachment.count, ActiveStorage::Blob.count] })
      end
    end

    context 'with a photo that carries EXIF metadata' do
      let(:dir) { Dir.mktmpdir }
      let(:media_attachment) do
        service.create_from_file(upload_of(write_tagged_image(File.join(dir, 'photo.jpg')), 'image/jpeg'))
      end

      after { FileUtils.remove_entry(dir) }

      it 'stores the file without the camera name and the location' do
        stored = media_attachment.file.download

        expect(stored).not_to include(UploadMediaHelpers::CAMERA_NAME)
        expect(Vips::Image.new_from_buffer(stored, '').get_fields.grep(/exif|xmp|orientation/)).to be_empty
        expect(media_attachment.file_size).to eq(stored.bytesize)
        expect(media_attachment.file.blob.byte_size).to eq(stored.bytesize)
      end

      it 'records the width and height of the picture as it is displayed' do
        expect(media_attachment).to have_attributes(width: 30, height: 80)
        expect(JSON.parse(media_attachment.metadata)).to include('width' => 30, 'height' => 80)
        expect(media_attachment.blurhash).not_to eq(BlurhashGenerator::PLACEHOLDER)
      end
    end

    context 'with an image in a format browsers do not show' do
      let(:dir) { Dir.mktmpdir }

      after { FileUtils.remove_entry(dir) }

      it 'stores it as JPEG and names it accordingly' do
        skip 'ffmpeg not available' unless ffmpeg_available?
        source = File.join(dir, 'photo.avif')
        skip 'AV1 encoder not available' unless run_ffmpeg('-f', 'lavfi', '-i', 'color=c=red:s=64x48', '-frames:v', '1',
                                                           '-c:v', 'libaom-av1', '-still-picture', '1', '-y', source)

        media_attachment = service.create_from_file(upload_of(source, 'image/avif'))

        expect(media_attachment).to have_attributes(content_type: 'image/jpeg', file_name: 'photo.jpg',
                                                    width: 64, height: 48)
        expect(media_attachment.file.blob).to have_attributes(content_type: 'image/jpeg')
        expect(media_attachment.file.blob.filename.to_s).to eq('photo.jpg')
        expect(media_attachment.file.download.byteslice(0, 3).bytes).to eq([0xFF, 0xD8, 0xFF])
      end
    end

    context 'with a video that carries its recording location' do
      let(:dir) { Dir.mktmpdir }

      before { skip 'ffmpeg not available' unless ffmpeg_available? }

      after { FileUtils.remove_entry(dir) }

      it 'stores the video without the location and with the size it plays at' do
        source = File.join(dir, 'clip.mp4')
        expect(write_tagged_video(source)).to be(true)
        expect(probe_video(source).dig('format', 'tags').keys).to include('title', 'location')

        media_attachment = service.create_from_file(upload_of(source, 'video/mp4'))
        stored = media_attachment.file.download
        File.binwrite(File.join(dir, 'stored.mp4'), stored)

        expect(probe_video(File.join(dir, 'stored.mp4')).dig('format', 'tags').keys).not_to include('title', 'location')
        expect(stored).not_to include('Secret Title')
        expect(media_attachment).to have_attributes(content_type: 'video/mp4', width: 48, height: 64,
                                                    file_size: stored.bytesize)
        expect(media_attachment.thumbnail).to be_attached
      end
    end

    context 'with an animated GIF' do
      let(:dir) { Dir.mktmpdir }

      before { skip 'ffmpeg not available' unless ffmpeg_available? }

      after { FileUtils.remove_entry(dir) }

      it 'stores the file as it is' do
        source = File.join(dir, 'anim.gif')
        expect(run_ffmpeg('-f', 'lavfi', '-i', 'testsrc=s=32x32:d=1:r=5', '-y', source)).to be(true)

        media_attachment = service.create_from_file(upload_of(source, 'image/gif'))

        expect(media_attachment.file.download).to eq(File.binread(source))
        expect(media_attachment).to have_attributes(content_type: 'image/gif', width: 32, height: 32)
      end
    end
  end

  describe 'private methods' do
    describe '#parse_video_info' do
      def ffprobe_output(stream)
        { 'streams' => [{ 'codec_type' => 'video', 'width' => 1920, 'height' => 1080 }.merge(stream)],
          'format' => { 'duration' => '3.0' } }.to_json
      end

      before { allow(service).to receive(:extract_blurhash_and_thumbnail).and_return([nil, nil]) }

      it 'swaps width and height of a video recorded upright on a phone' do
        output = ffprobe_output('side_data_list' => [{ 'side_data_type' => 'Display Matrix', 'rotation' => -90 }])

        expect(service.send(:parse_video_info, output, '/tmp/v.mp4')).to include(width: 1080, height: 1920)
      end

      it 'also reads the rotation that older FFmpeg puts in the tags' do
        output = ffprobe_output('tags' => { 'rotate' => '270' })

        expect(service.send(:parse_video_info, output, '/tmp/v.mp4')).to include(width: 1080, height: 1920)
      end

      it 'keeps width and height of a video turned upside down or not turned' do
        upside_down = ffprobe_output('side_data_list' => [{ 'rotation' => 180 }])

        expect(service.send(:parse_video_info, upside_down, '/tmp/v.mp4')).to include(width: 1920, height: 1080)
        expect(service.send(:parse_video_info, ffprobe_output({}), '/tmp/v.mp4')).to include(width: 1920, height: 1080)
      end
    end

    describe '#extract_image_metadata' do
      let(:uploaded_file) do
        file_path = Rails.root.join('spec', 'fixtures', 'files', 'test_image.png')
        tempfile = Tempfile.new(['test_image', '.png'])
        tempfile.binmode
        tempfile.write(File.read(file_path))
        tempfile.rewind
        ActionDispatch::Http::UploadedFile.new(
          filename: 'test.png',
          type: 'image/png',
          tempfile: tempfile
        )
      end

      before do
        skip 'Test image file not found' unless Rails.root.join('spec', 'fixtures', 'files', 'test_image.png').exist?
      end

      it 'returns image dimensions and blurhash' do
        metadata = service.send(:extract_image_metadata, uploaded_file.path)

        expect(metadata).to include(:width, :height, :blurhash)
        expect(metadata[:width]).to be > 0
        expect(metadata[:height]).to be > 0
        expect(metadata[:blurhash]).to be_present
      end
    end

    describe '#extract_video_metadata' do
      let(:dir) { Dir.mktmpdir }

      before { skip 'ffmpeg not available' unless system('ffmpeg', '-version', out: File::NULL, err: File::NULL) }

      after { FileUtils.remove_entry(dir) }

      it 'creates a thumbnail for a video shorter than 1 second' do
        path = File.join(dir, 'short.mp4')
        system('ffmpeg', '-v', 'error', '-f', 'lavfi', '-i', 'color=c=red:s=64x48:d=0.5',
               '-pix_fmt', 'yuv420p', '-y', path, exception: true)

        metadata = service.send(:extract_video_metadata, path)

        expect(metadata).to include(width: 64, height: 48)
        expect(metadata[:thumbnail_path]).to be_present
        expect(File.size(metadata[:thumbnail_path])).to be_positive
        expect(metadata[:blurhash]).not_to eq('L0Eyb[0000000000000000000000')
      ensure
        FileUtils.rm_f(metadata[:thumbnail_path]) if metadata&.dig(:thumbnail_path)
      end
    end

    describe '#generate_blurhash_from_vips' do
      before do
        skip 'Test image file not found' unless Rails.root.join('spec', 'fixtures', 'files', 'test_image.png').exist?
      end

      it 'generates valid blurhash from vips image' do
        require 'vips'
        image = Vips::Image.new_from_file(Rails.root.join('spec', 'fixtures', 'files', 'test_image.png').to_s)

        blurhash = service.send(:generate_blurhash_from_vips, image)

        expect(blurhash).to be_present
        expect(blurhash).to be_a(String)
        expect(blurhash.length).to be > 0
      end

      # 代替値(単色)ではなく、画像から計算した4x4成分のblurhashになる
      it 'encodes the actual image instead of falling back to the placeholder' do
        require 'vips'
        red = Vips::Image.black(32, 32).new_from_image([220, 30, 30])
        blue = Vips::Image.black(32, 32).new_from_image([30, 30, 220])
        image = red.join(blue, :horizontal).copy(interpretation: :srgb)

        blurhash = service.send(:generate_blurhash_from_vips, image)

        expect(blurhash).not_to eq('L0Eyb[0000000000000000000000')
        expect(Blurhash.components(blurhash)).to eq([4, 4])
      end

      it 'handles errors and returns fallback blurhash' do
        require 'vips'
        invalid_image = instance_double(Vips::Image)
        allow(invalid_image).to receive(:width).and_raise(StandardError.new('Test error'))

        blurhash = service.send(:generate_blurhash_from_vips, invalid_image)

        expect(blurhash).to eq('L0Eyb[0000000000000000000000')
      end
    end
  end
end
