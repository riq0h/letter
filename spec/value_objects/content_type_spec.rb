# frozen_string_literal: true

require 'rails_helper'

RSpec.describe ContentType do
  describe '.from_filename' do
    it 'detects JPEG images' do
      content_type = described_class.from_filename('image.jpg')
      expect(content_type.mime_type).to eq('image/jpeg')
    end

    it 'detects PNG images' do
      content_type = described_class.from_filename('image.png')
      expect(content_type.mime_type).to eq('image/png')
    end

    it 'detects GIF images' do
      content_type = described_class.from_filename('image.gif')
      expect(content_type.mime_type).to eq('image/gif')
    end

    it 'detects WebP images' do
      content_type = described_class.from_filename('image.webp')
      expect(content_type.mime_type).to eq('image/webp')
    end

    it 'detects MP4 videos' do
      content_type = described_class.from_filename('video.mp4')
      expect(content_type.mime_type).to eq('video/mp4')
    end

    it 'detects WebM videos' do
      content_type = described_class.from_filename('video.webm')
      expect(content_type.mime_type).to eq('video/webm')
    end

    it 'detects MOV videos' do
      content_type = described_class.from_filename('video.mov')
      expect(content_type.mime_type).to eq('video/quicktime')
    end

    it 'detects MP3 audio' do
      content_type = described_class.from_filename('audio.mp3')
      expect(content_type.mime_type).to eq('audio/mpeg')
    end

    it 'detects WAV audio' do
      content_type = described_class.from_filename('audio.wav')
      expect(content_type.mime_type).to eq('audio/wave')
    end

    it 'detects FLAC audio' do
      content_type = described_class.from_filename('audio.flac')
      expect(content_type.mime_type).to eq('audio/flac')
    end

    it 'handles case-insensitive extensions' do
      content_type = described_class.from_filename('image.JPG')
      expect(content_type.mime_type).to eq('image/jpeg')
    end

    it 'returns default MIME type for unknown extensions' do
      content_type = described_class.from_filename('file.unknown')
      expect(content_type.mime_type).to eq('application/octet-stream')
    end

    it 'returns default MIME type for blank filename' do
      content_type = described_class.from_filename('')
      expect(content_type.mime_type).to eq('application/octet-stream')
    end

    it 'returns default MIME type for nil filename' do
      content_type = described_class.from_filename(nil)
      expect(content_type.mime_type).to eq('application/octet-stream')
    end
  end

  describe '#to_s' do
    it 'returns the MIME type' do
      content_type = described_class.new('image/jpeg')
      expect(content_type.to_s).to eq('image/jpeg')
    end
  end

  describe 'immutability' do
    it 'is immutable' do
      content_type = described_class.new('image/jpeg')
      expect(content_type).to be_frozen
    end
  end
end
