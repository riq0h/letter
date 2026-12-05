# frozen_string_literal: true

require 'rails_helper'

# リンクカード・絵文字の取得は、転送先が内部のアドレスなら追わない
RSpec.describe 'Fetches that follow redirects' do # rubocop:disable RSpec/DescribeClass
  def redirect_to(location)
    instance_double(HTTParty::Response, code: 302, body: '', success?: false, headers: { 'location' => location })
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
    allow(HTTParty).to receive(:get).and_return(redirect_to('http://127.0.0.1/admin'))

    expect(OgpFetcher.fetch('https://news.example/article')).to be_nil
    expect(HTTParty).to have_received(:get).once
  end

  it 'does not follow an emoji image redirect to an internal address' do
    resolve_publicly(RemoteEmojiCopyService)
    allow(HTTParty).to receive(:get).and_return(redirect_to('http://10.0.0.1/secret.png'))

    expect { RemoteEmojiCopyService.new.send(:download_image, 'https://cdn.remote.example/blobcat.png') }
      .to raise_error(/SSRF protection/)
    expect(HTTParty).to have_received(:get).once
  end

  it 'does not follow a WebFinger redirect to an internal address' do
    resolve_publicly(WebFingerService)
    allow(HTTParty).to receive(:get).and_return(redirect_to('http://127.0.0.1/.well-known/webfinger'))

    expect(WebFingerService.new.send(:fetch_webfinger, 'alice', 'remote.example')).to be_nil
    expect(HTTParty).to have_received(:get)
      .with('https://remote.example/.well-known/webfinger?resource=acct%3Aalice%40remote.example', anything).once
  end

  it 'does not ask a server whose name resolves to an internal address for its emojis' do
    allow_any_instance_of(RemoteEmojiDiscoveryService).to receive(:resolve_host).and_return([IPAddr.new('10.0.0.5')])
    allow(HTTParty).to receive(:get)

    RemoteEmojiDiscoveryService.new.discover_from_domain('internal.example')

    expect(HTTParty).not_to have_received(:get)
  end
end
