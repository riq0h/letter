# frozen_string_literal: true

require 'rails_helper'

# 動画から切り出したサムネイルの一時ファイルは、添付するまで残る(GCで消えない)
RSpec.describe MediaAttachmentCreationService do
  it 'keeps the extracted thumbnail file until it is attached' do
    service = described_class.new(user: create(:actor), description: nil)
    allow(VideoFrameExtractor).to receive(:extract) do |_source, output, **|
      FileUtils.cp(Rails.root.join('spec/fixtures/files/test_image.png'), output)
      true
    end

    paths = Array.new(20) { service.send(:extract_blurhash_and_thumbnail, 'video.mp4').last }
    GC.start
    GC.start

    expect(paths.map { |path| File.exist?(path) }).to all(be(true))
  ensure
    Array(paths).compact.each { |path| FileUtils.rm_f(path) }
  end

  it 'removes the extracted thumbnail file when storing the upload fails' do
    service = described_class.new(user: create(:actor), description: nil)
    thumbnail = Tempfile.create(['thumb', '.jpg']).tap(&:close).path
    allow(UploadedMediaSanitizer).to receive(:sanitize).and_return(nil)
    allow(service).to receive(:extract_file_metadata).and_return({ thumbnail_path: thumbnail })
    allow(service).to receive(:create_storage_blob).and_raise(IOError, 'storage is down')
    upload = Rack::Test::UploadedFile.new(Rails.root.join('spec/fixtures/files/test_image.png'), 'image/png')

    expect { service.create_from_file(upload) }.to raise_error(IOError)
    expect(File.exist?(thumbnail)).to be(false)
  ensure
    FileUtils.rm_f(thumbnail) if thumbnail
  end
end
