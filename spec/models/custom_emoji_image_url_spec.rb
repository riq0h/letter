# frozen_string_literal: true

require 'rails_helper'

RSpec.describe CustomEmoji do
  describe 'image URL of a remote emoji' do
    it 'accepts an https URL' do
      expect(build(:custom_emoji, :remote, image_url: 'https://cdn.remote.example/blobcat.png')).to be_valid
    end

    it 'rejects a javascript: URL' do
      emoji = build(:custom_emoji, :remote, image_url: 'javascript:alert(1)')

      expect(emoji).not_to be_valid
      expect(emoji.errors[:image_url]).to be_present
    end

    it 'rejects a URL with a quote in it' do
      expect(build(:custom_emoji, :remote, image_url: 'https://cdn.remote.example/e.png" onerror="alert(1)')).not_to be_valid
    end

    it 'rejects a URL without a host' do
      expect(build(:custom_emoji, :remote, image_url: 'https:///blobcat.png')).not_to be_valid
    end

    it 'checks the stored value even when the image is already cached' do
      emoji = create(:custom_emoji, :remote)
      allow(emoji).to receive(:url).and_return('https://media.example/cache/abc')
      emoji.image_url = 'javascript:alert(1)'

      expect(emoji).not_to be_valid
    end

    it 'still lets an emoji whose stored URL is invalid be disabled' do
      emoji = create(:custom_emoji, :remote)
      emoji.update_column(:image_url, 'javascript:alert(1)')

      expect(emoji.update(disabled: true)).to be(true)
    end
  end

  describe '.valid_remote_image_url?' do
    it 'accepts http and https URLs with a host' do
      expect(described_class.valid_remote_image_url?('http://remote.example/a.png')).to be(true)
      expect(described_class.valid_remote_image_url?('https://remote.example/files/%E7%8C%AB.png')).to be(true)
      expect(described_class.valid_remote_image_url?('https://remote.example/files/blob cat.png')).to be(true)
    end

    it 'rejects other values' do
      expect(described_class.valid_remote_image_url?('data:image/png;base64,AAAA')).to be(false)
      expect(described_class.valid_remote_image_url?('//remote.example/a.png')).to be(false)
      expect(described_class.valid_remote_image_url?("https://remote.example/a'.png")).to be(false)
      expect(described_class.valid_remote_image_url?('https://remote.example\\@evil.example/a.png')).to be(false)
      expect(described_class.valid_remote_image_url?("https://remote.example/a.png\nx")).to be(false)
      expect(described_class.valid_remote_image_url?(['https://remote.example/a.png'])).to be(false)
      expect(described_class.valid_remote_image_url?(nil)).to be(false)
    end
  end
end
