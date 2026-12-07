# frozen_string_literal: true

require 'rails_helper'
require Rails.root.join('spec/support/upload_media_helpers')

# 自分のアバターとヘッダーは、向きを直し、メタデータ(位置情報・機器の情報など)を外して保存する
RSpec.describe ActorImageProcessor do
  include UploadMediaHelpers

  let(:dir) { Dir.mktmpdir }
  let(:owner) { create(:actor, local: true) }

  after { FileUtils.remove_entry(dir) }

  def tagged_upload(extension)
    File.open(write_tagged_image(File.join(dir, "photo#{extension}")), 'rb')
  end

  def stored_image(attached)
    Vips::Image.new_from_buffer(attached.download, '')
  end

  describe 'the avatar of the local account' do
    it 'is stored upright and without the metadata of the uploaded photo' do
      upload = tagged_upload('.jpg')
      expect(upload.read).to include(UploadMediaHelpers::CAMERA_NAME)

      described_class.new(owner).attach_avatar_with_folder(io: upload, filename: 'photo.jpg', content_type: 'image/jpeg')

      image = stored_image(owner.avatar)
      expect(owner.avatar.download).not_to include(UploadMediaHelpers::CAMERA_NAME)
      expect(image.get_fields.grep(/exif|xmp|orientation|iptc/)).to be_empty
      expect([image.width, image.height]).to eq([400, 400])
      # 元の左端(赤)が上に、右端(青)が下に来る
      expect(image.getpoint(200, 20).first).to be > 150
      expect(image.getpoint(200, 380).last).to be > 150
    end

    it 'is not stored when the image cannot be read' do
      broken = StringIO.new("\xFF\xD8\xFF\xE0\x00\x10JFIF\x00 #{UploadMediaHelpers::CAMERA_NAME}".b)

      expect do
        described_class.new(owner).attach_avatar_with_folder(io: broken, filename: 'photo.jpg', content_type: 'image/jpeg')
      end.to raise_error(UploadedMediaSanitizer::Error)
      expect(owner.avatar).not_to be_attached
    end
  end

  describe 'the header of the local account' do
    { 'image/jpeg' => '.jpg', 'image/png' => '.png', 'image/webp' => '.webp' }.each do |content_type, extension|
      it "is stored upright and without metadata for a #{content_type} upload" do
        described_class.new(owner).attach_header_with_folder(io: tagged_upload(extension), filename: "photo#{extension}",
                                                             content_type: content_type)

        image = stored_image(owner.header)
        expect(owner.header.blob).to have_attributes(content_type: content_type, filename: ActiveStorage::Filename.new("photo#{extension}"))
        expect(owner.header.download).not_to include(UploadMediaHelpers::CAMERA_NAME)
        expect(image.get_fields.grep(/exif|xmp|orientation|iptc/)).to be_empty
        expect([image.width, image.height]).to eq([30, 80])
        expect(image.getpoint(15, 5).first).to be > 150
        expect(image.getpoint(15, 75).last).to be > 150
      end
    end

    it 'stores a GIF as it was uploaded' do
      gif = "GIF89a\x01\x00\x01\x00\x80\x00\x00\x00\x00\x00\xFF\xFF\xFF!\xF9\x04\x01\x00\x00\x00\x00," \
            "\x00\x00\x00\x00\x01\x00\x01\x00\x00\x02\x02D\x01\x00;".b

      described_class.new(owner).attach_header_with_folder(io: StringIO.new(gif), filename: 'banner.gif', content_type: 'image/gif')

      expect(owner.header.download).to eq(gif)
    end

    it 'is not stored when the image cannot be read' do
      broken = StringIO.new("\xFF\xD8\xFF\xE0\x00\x10JFIF\x00 #{UploadMediaHelpers::CAMERA_NAME}".b)

      expect do
        described_class.new(owner).attach_header_with_folder(io: broken, filename: 'photo.jpg', content_type: 'image/jpeg')
      end.to raise_error(UploadedMediaSanitizer::Error)
      expect(owner.header).not_to be_attached
    end

    it 'is not stored when the file is not a raster image' do
      svg = StringIO.new('<svg xmlns="http://www.w3.org/2000/svg" width="8" height="8"><rect width="8" height="8"/></svg>')

      expect do
        described_class.new(owner).attach_header_with_folder(io: svg, filename: 'banner.svg', content_type: 'image/svg+xml')
      end.to raise_error(UploadedMediaSanitizer::Error)
      expect(owner.header).not_to be_attached
    end
  end

  it 'stores the header of a remote account as it was received' do
    remote = create(:actor, :remote)
    bytes = File.binread(write_tagged_image(File.join(dir, 'remote.jpg')))

    described_class.new(remote).attach_header_with_folder(io: StringIO.new(bytes), filename: 'remote.jpg', content_type: 'image/jpeg')

    expect(remote.header.download).to eq(bytes)
  end
end
