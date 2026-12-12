# frozen_string_literal: true

require 'rails_helper'

RSpec.describe RemoteEmojiCopyService do
  describe '#cache_in_place' do
    let(:service) { described_class.new }

    it 'downloads and attaches the image to the remote emoji itself (no local copy)' do
      emoji = create(:custom_emoji, :remote, image_url: 'https://remote.example.com/e.png')
      allow(service).to receive(:download_image).with('https://remote.example.com/e.png')
                                                .and_return('dummy_image_data')

      result = service.cache_in_place(emoji)

      expect(result[:success]).to be true
      expect(emoji.reload.image.attached?).to be true
      # ローカルコピー(domain: nil)は作られない
      expect(CustomEmoji.local.count).to eq(0)
    end

    it 'stores the cached image under the cache/ folder (not emoji/)' do
      emoji = create(:custom_emoji, :remote, image_url: 'https://remote.example.com/e.png')
      allow(service).to receive(:download_image).and_return('dummy_image_data')

      expect(emoji).to receive(:attach_image_with_folder).with(hash_including(folder: 'cache'))
      service.cache_in_place(emoji)
    end

    it 'skips when already attached' do
      emoji = create(:custom_emoji, :remote)
      emoji.image.attach(io: StringIO.new('img'), filename: 'e.png', content_type: 'image/png')

      expect(service).not_to receive(:download_image)
      expect(service.cache_in_place(emoji)[:success]).to be true
    end

    it 'keeps the image another job cached while this one was downloading' do
      emoji = create(:custom_emoji, :remote, image_url: 'https://remote.example.com/e.png', skip_image_prefetch: true)
      allow(service).to receive(:download_image) do
        CustomEmoji.find(emoji.id).image.attach(io: StringIO.new('first'), filename: 'e.png', content_type: 'image/png')
        'second'
      end

      result = service.cache_in_place(CustomEmoji.find(emoji.id))

      expect(result[:success]).to be true
      expect(emoji.reload.image.download).to eq('first')
      expect(ActiveStorage::Attachment.where(record: emoji, name: 'image').count).to eq(1)
    end

    it 'refuses local emoji' do
      local = build(:custom_emoji, domain: nil, shortcode: 'smile')
      local.image.attach(io: StringIO.new('img'), filename: 'smile.png', content_type: 'image/png')
      local.save!
      expect(service.cache_in_place(local)[:success]).to be false
    end

    it 'accepts an image served as application/octet-stream by sniffing real bytes (an APNG from a Misskey server)' do
      emoji = create(:custom_emoji, :remote, image_url: 'https://remote.example.com/e.apng')
      # テスト用ドメインは名前解決できずSSRFチェックで弾かれるため無効化
      allow(service).to receive(:validate_url_for_ssrf!).and_return(true)
      png_bytes = "\x89PNG\r\n\x1a\n#{'x' * 32}".b
      response = instance_double(OutboundHttp::Response, success?: true, code: 200,
                                                         headers: { 'content-type' => 'application/octet-stream' },
                                                         body: png_bytes)
      allow(OutboundHttp).to receive(:get).and_return(response)

      result = service.cache_in_place(emoji)

      expect(result[:success]).to be true
      expect(emoji.reload.image.attached?).to be true
    end

    it 'still rejects non-image bytes even with a bogus content type' do
      emoji = create(:custom_emoji, :remote, image_url: 'https://remote.example.com/fake.png')
      allow(service).to receive(:validate_url_for_ssrf!).and_return(true)
      response = instance_double(OutboundHttp::Response, success?: true, code: 200,
                                                         headers: { 'content-type' => 'application/octet-stream' },
                                                         body: '<html><body>error page</body></html>')
      allow(OutboundHttp).to receive(:get).and_return(response)

      result = service.cache_in_place(emoji)

      expect(result[:success]).to be false
      expect(emoji.reload.image.attached?).to be false
    end

    it 'returns failure (without raising) when download fails' do
      emoji = create(:custom_emoji, :remote, image_url: 'https://remote.example.com/e.png')
      allow(service).to receive(:download_image).and_raise(StandardError, 'boom')

      result = service.cache_in_place(emoji)

      expect(result[:success]).to be false
      expect(emoji.reload.image.attached?).to be false
    end
  end

  describe 'downloading an emoji image' do
    let(:service) { described_class.new }
    let(:url) { 'https://remote.example.com/emoji/blobcat.png' }
    let(:png_bytes) { "\x89PNG\r\n\x1a\n#{'x' * 32}".b }

    before { allow(service).to receive(:validate_url_for_ssrf!).and_return(true) }

    def served(body, content_type = 'image/png')
      allow(OutboundHttp).to receive(:get)
        .and_return(OutboundHttp::Response.new(code: 200, body: body, headers: { 'Content-Type' => content_type }))
    end

    it 'stops reading at 512 KB instead of reading the whole image first' do
      served(png_bytes)

      expect(service.send(:download_image, url)).to eq(png_bytes)
      expect(OutboundHttp).to have_received(:get).with(url, hash_including(max_body_size: 512.kilobytes))
    end

    it 'does not take an image over the limit' do
      allow(OutboundHttp).to receive(:get).and_raise(OutboundHttp::BodyTooLargeError, 'Body size exceeds limit of 524288')
      emoji = create(:custom_emoji, :remote, image_url: url)

      expect(service.cache_in_place(emoji)).to include(success: false)
      expect(emoji.reload.image).not_to be_attached
    end

    it 'does not take an SVG, whatever Content-Type it is served with' do
      svg = '<svg xmlns="http://www.w3.org/2000/svg"><script>alert(1)</script></svg>'

      ['image/svg+xml', 'image/png', 'application/octet-stream'].each do |content_type|
        served(svg, content_type)

        expect { service.send(:download_image, url) }.to raise_error(/Unsupported image type/), content_type
      end
    end

    it 'takes GIF, WebP and JPEG images' do
      gif = "GIF89a#{'x' * 32}".b
      webp = "RIFF\x24\x00\x00\x00WEBPVP8 #{'x' * 32}".b
      jpeg = "\xFF\xD8\xFF\xE0\x00\x10JFIF\x00#{'x' * 32}".b

      [gif, webp, jpeg].each do |bytes|
        served(bytes, 'application/octet-stream')

        expect(service.send(:download_image, url)).to eq(bytes)
      end
    end
  end
end
