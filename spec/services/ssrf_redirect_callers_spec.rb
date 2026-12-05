# frozen_string_literal: true

require 'rails_helper'

# リンクカード・絵文字の取得は、転送先が内部のアドレスなら追わない
RSpec.describe 'Fetches that follow redirects' do # rubocop:disable RSpec/DescribeClass
  def redirect_to(location)
    instance_double(OutboundHttp::Response, code: 302, body: '', success?: false, headers: { 'location' => location })
  end

  def resolve_publicly(klass)
    allow_any_instance_of(klass).to receive(:resolve_host) do |_instance, host|
      [IPAddr.new(host)]
    rescue IPAddr::InvalidAddressError
      [IPAddr.new('93.184.216.34')]
    end
  end

  it 'does not follow a link card redirect to an internal address' do
    resolve_publicly(OgpFetcher)
    allow(OutboundHttp).to receive(:get).and_return(redirect_to('http://127.0.0.1/admin'))

    expect(OgpFetcher.fetch('https://news.example/article')).to be_nil
    expect(OutboundHttp).to have_received(:get).once
  end

  it 'does not follow an emoji image redirect to an internal address' do
    resolve_publicly(RemoteEmojiCopyService)
    allow(OutboundHttp).to receive(:get).and_return(redirect_to('http://10.0.0.1/secret.png'))

    expect { RemoteEmojiCopyService.new.send(:download_image, 'https://cdn.remote.example/blobcat.png') }
      .to raise_error(/SSRF protection/)
    expect(OutboundHttp).to have_received(:get).once
  end

  it 'does not follow a WebFinger redirect to an internal address' do
    resolve_publicly(WebFingerService)
    allow(OutboundHttp).to receive(:get).and_return(redirect_to('http://127.0.0.1/.well-known/webfinger'))

    expect(WebFingerService.new.send(:fetch_webfinger, 'alice', 'remote.example')).to be_nil
    expect(OutboundHttp).to have_received(:get)
      .with('https://remote.example/.well-known/webfinger?resource=acct%3Aalice%40remote.example', anything).once
  end

  it 'does not ask a server whose name resolves to an internal address for its emojis' do
    allow_any_instance_of(RemoteEmojiDiscoveryService).to receive(:resolve_host).and_return([IPAddr.new('10.0.0.5')])
    allow(OutboundHttp).to receive(:get)

    RemoteEmojiDiscoveryService.new.discover_from_domain('internal.example')

    expect(OutboundHttp).not_to have_received(:get)
  end

  it 'reads only the first 2 MB of a page for a link card' do
    resolve_publicly(OgpFetcher)
    page = OutboundHttp::Response.new(code: 200, body: '<html><head><title>Long page</title></head></html>', truncated: true)
    allow(OutboundHttp).to receive(:get).and_return(page)

    expect(OgpFetcher.fetch('https://news.example/article')).to include(title: 'Long page')
    expect(OutboundHttp).to have_received(:get)
      .with('https://news.example/article', hash_including(max_body_size: 2.megabytes, truncate: true))
  end

  it 'makes a link card from a page cut in the middle of a multibyte character' do
    resolve_publicly(OgpFetcher)
    html = '<html><head><meta charset="utf-8"><title>Long page</title></head><body>日本語'
    cut = html.byteslice(0, html.bytesize - 1).force_encoding(Encoding::UTF_8)
    allow(OutboundHttp).to receive(:get).and_return(OutboundHttp::Response.new(code: 200, body: cut, truncated: true))

    expect(cut).not_to be_valid_encoding
    expect(OgpFetcher.fetch('https://news.example/article')).to include(title: 'Long page')
  end

  it 'gives up on a WebFinger answer over the size limit' do
    resolve_publicly(WebFingerService)
    allow(OutboundHttp).to receive(:get).and_raise(OutboundHttp::BodyTooLargeError, 'Body size exceeds limit of 2097152')

    expect(WebFingerService.new.send(:fetch_webfinger, 'alice', 'remote.example')).to be_nil
  end

  it 'takes at most the configured number of emojis from one server' do
    resolve_publicly(RemoteEmojiDiscoveryService)
    stub_const('RemoteEmojiDiscoveryService::MAX_EMOJIS_PER_DOMAIN', 2)
    list = Array.new(5) { |i| { 'shortcode' => "blob#{i}", 'url' => "https://remote.example/emoji/blob#{i}.png" } }
    allow(OutboundHttp).to receive(:get) do |url, **|
      if url.end_with?('/api/v1/custom_emojis')
        OutboundHttp::Response.new(code: 200, body: list.to_json)
      else
        OutboundHttp::Response.new(code: 404)
      end
    end

    RemoteEmojiDiscoveryService.new.discover_from_domain('remote.example')

    expect(CustomEmoji.where(domain: 'remote.example').count).to eq(2)
    expect(OutboundHttp).to have_received(:get)
      .with('https://remote.example/api/v1/custom_emojis', hash_including(max_body_size: 8.megabytes))
  end
end
