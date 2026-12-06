# frozen_string_literal: true

require 'rails_helper'

RSpec.describe MediaAttachment, type: :model do
  subject(:media_attachment) { build(:media_attachment) }

  describe 'media type methods' do
    context 'when media is image' do
      let(:image_media) { build(:media_attachment, media_type: 'image') }

      it '#image? returns true' do
        expect(image_media.image?).to be true
      end

      it '#video? returns false' do
        expect(image_media.video?).to be false
      end

      it '#audio? returns false' do
        expect(image_media.audio?).to be false
      end
    end

    context 'when media is video' do
      let(:video_media) { build(:media_attachment, :video) }

      it '#video? returns true' do
        expect(video_media.video?).to be true
      end

      it '#image? returns false' do
        expect(video_media.image?).to be false
      end
    end
  end

  describe 'MIME subtype alias validation' do
    it 'accepts video/quicktime as valid video content type' do
      media = build(:media_attachment, :video, content_type: 'video/quicktime', file_name: 'video.mov')
      expect(media).to be_valid
    end

    it 'accepts audio/mpeg as valid audio content type' do
      media = build(:media_attachment, :audio, content_type: 'audio/mpeg', file_name: 'audio.mp3')
      expect(media).to be_valid
    end

    it 'rejects an uploaded video of an unsupported type' do
      media = build(:media_attachment, :video, content_type: 'video/x-unknown', remote_url: nil)
      expect(media).not_to be_valid
      expect(media.errors[:content_type]).to be_present
    end
  end

  describe 'remote attachments of an unsupported type' do
    it 'keeps a file of unknown type as a document' do
      media = build(:media_attachment, content_type: 'application/octet-stream',
                                       remote_url: 'https://remote.example/files/3f2a9c', file_name: '3f2a9c')

      expect(media).to be_valid
      expect(media.media_type).to eq('document')
      expect(media.supported_format?).to be false
    end

    it 'keeps an image the server cannot show as a document' do
      media = build(:media_attachment, content_type: 'image/svg+xml',
                                       remote_url: 'https://remote.example/files/logo.svg', file_name: 'logo.svg')

      expect(media).to be_valid
      expect(media.media_type).to eq('document')
    end

    it 'leaves a supported image as an image' do
      media = build(:media_attachment, content_type: 'image/jpeg; charset=binary')

      expect(media).to be_valid
      expect(media.media_type).to eq('image')
      expect(media.supported_format?).to be true
    end
  end

  describe 'URL generation' do
    it '#url returns the remote URL when present' do
      media_attachment.remote_url = 'https://example.com/test.jpg'
      expect(media_attachment.url).to eq('https://example.com/test.jpg')
    end

    it '#preview_url returns the same as url for remote files' do
      media_attachment.remote_url = 'https://example.com/test.jpg'
      expect(media_attachment.preview_url).to eq(media_attachment.url)
    end
  end

  describe 'an attachment with neither a file nor a remote URL' do
    it 'is not valid' do
      media = build(:media_attachment, remote_url: nil)

      expect(media).not_to be_valid
      expect(media.errors[:remote_url]).to include("can't be blank")
    end
  end
end
