# frozen_string_literal: true

require 'rails_helper'

# アップロードした動画の寸法とサムネイルの記録。寸法が分からなければ空(nil)のままにし、
# APIのmetaに幅0・高さ0を出さない。サムネイルの一時ファイルの場所は記録に残さない
RSpec.describe MediaAttachmentCreationService do
  let(:user) { create(:actor) }
  let(:service) { described_class.new(user: user) }

  def ffprobe_output(stream)
    { 'streams' => [{ 'codec_type' => 'video', 'width' => 1920, 'height' => 1080 }.merge(stream)],
      'format' => { 'duration' => '3.0' } }.to_json
  end

  describe 'reading the size of a video' do
    before { allow(service).to receive(:extract_blurhash_and_thumbnail).and_return([nil, nil]) }

    it 'leaves the size unknown rather than zero when ffprobe does not report it' do
      result = service.send(:parse_video_info, ffprobe_output('width' => 0, 'height' => nil), '/tmp/v.mp4')

      expect(result).to include(width: nil, height: nil)
    end

    it 'returns nothing when the file has no video stream' do
      output = { 'streams' => [{ 'codec_type' => 'audio' }], 'format' => {} }.to_json

      expect(service.send(:parse_video_info, output, '/tmp/v.mp4')).to eq({})
    end

    it 'returns nothing when ffprobe cannot read the file' do
      Tempfile.create(['broken', '.mp4']) do |file|
        file.write('not a video')
        file.flush

        expect(service.send(:extract_video_info_with_ffprobe, file.path)).to eq({})
      end
    end

    it 'returns nothing when reading the video fails' do
      allow(service).to receive(:extract_video_info_with_ffprobe).and_raise(IOError, 'broken pipe')
      uploaded = ActionDispatch::Http::UploadedFile.new(filename: 'clip.mp4', type: 'video/mp4',
                                                        tempfile: Tempfile.new(['clip', '.mp4']))

      expect(service.send(:extract_video_metadata, uploaded)).to eq({})
    end
  end

  describe 'creating a video attachment' do
    let(:dir) { Dir.mktmpdir }

    before { skip 'ffmpeg not available' unless system('ffmpeg', '-version', out: File::NULL, err: File::NULL) }

    after { FileUtils.remove_entry(dir) }

    # サムネイルの一時ファイルは添付にした後で消える。その場所を記録に残さない
    it 'attaches the thumbnail without keeping the path of its temporary file' do
      path = File.join(dir, 'clip.mp4')
      system('ffmpeg', '-v', 'error', '-f', 'lavfi', '-i', 'color=c=blue:s=64x48:d=1',
             '-pix_fmt', 'yuv420p', '-y', path, exception: true)
      uploaded = ActionDispatch::Http::UploadedFile.new(filename: 'clip.mp4', type: 'video/mp4',
                                                        tempfile: File.open(path, 'rb'))

      media_attachment = service.create_from_file(uploaded)

      expect(media_attachment.reload.thumbnail).to be_attached
      expect(media_attachment).to have_attributes(width: 64, height: 48, metadata: nil)
    end
  end
end
