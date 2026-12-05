# frozen_string_literal: true

require 'rails_helper'

RSpec.describe SsrfProtection do
  let(:checker) do
    Class.new do
      include SsrfProtection

      public :private_ip?, :ssrf_safe_get
    end.new
  end

  def response(code, location: nil, body: '')
    instance_double(HTTParty::Response, code: code, body: body, success?: code.between?(200, 299),
                                        headers: location ? { 'location' => location } : {})
  end

  before do
    allow(checker).to receive(:resolve_host) do |host|
      [IPAddr.new(host)]
    rescue IPAddr::InvalidAddressError
      [IPAddr.new(host == 'internal.example' ? '10.0.0.5' : '93.184.216.34')]
    end
  end

  describe '#private_ip?' do
    it 'refuses the ranges Mastodon refuses' do
      %w[100.64.0.1 100.127.255.254 192.0.0.8 198.18.0.1 224.0.0.1 240.0.0.1 255.255.255.255
         :: ::1 ::ffff:127.0.0.1 64:ff9b::7f00:1 64:ff9b:1::7f00:1 2002:7f00:1:: 2001::1 3fff::1 ff02::1 fd00::1].each do |ip|
        expect(checker.private_ip?(ip)).to be(true), ip
      end
    end

    it 'allows ordinary global addresses' do
      %w[93.184.216.34 1.1.1.1 2606:4700:4700::1111].each do |ip|
        expect(checker.private_ip?(ip)).to be(false), ip
      end
    end
  end

  describe '#ssrf_safe_get' do
    it 'follows redirects between public addresses' do
      allow(HTTParty).to receive(:get).with('https://a.example/start', hash_including(follow_redirects: false))
                                      .and_return(response(302, location: '/next'))
      allow(HTTParty).to receive(:get).with('https://a.example/next', hash_including(follow_redirects: false))
                                      .and_return(response(200, body: 'ok'))

      expect(checker.ssrf_safe_get('https://a.example/start').body).to eq('ok')
    end

    it 'does not follow a redirect to an internal address' do
      allow(HTTParty).to receive(:get).and_return(response(302, location: 'http://127.0.0.1/admin'))

      expect(checker.ssrf_safe_get('https://a.example/start')).to be_nil
      expect(HTTParty).to have_received(:get).once
    end

    it 'does not follow a redirect to a host that resolves to an internal address' do
      allow(HTTParty).to receive(:get).and_return(response(302, location: 'https://internal.example/'))

      expect(checker.ssrf_safe_get('https://a.example/start')).to be_nil
      expect(HTTParty).to have_received(:get).once
    end

    it 'follows an absolute redirect to another public host, passing the options on every hop' do
      allow(HTTParty).to receive(:get).with('https://a.example/start', hash_including(timeout: 5, follow_redirects: false))
                                      .and_return(response(301, location: 'https://b.example/next'))
      allow(HTTParty).to receive(:get).with('https://b.example/next', hash_including(timeout: 5, follow_redirects: false))
                                      .and_return(response(200, body: 'ok'))

      expect(checker.ssrf_safe_get('https://a.example/start', timeout: 5).body).to eq('ok')
    end

    it 'follows a Location with spaces or non-ASCII characters' do
      allow(HTTParty).to receive(:get).with('https://a.example/start', anything)
                                      .and_return(response(302, location: '/画像 1.png'))
      allow(HTTParty).to receive(:get).with('https://a.example/%E7%94%BB%E5%83%8F%201.png', anything)
                                      .and_return(response(200, body: 'image'))

      expect(checker.ssrf_safe_get('https://a.example/start').body).to eq('image')
    end

    it 'does not make any request when the first URL is internal' do
      allow(HTTParty).to receive(:get)

      expect(checker.ssrf_safe_get('http://10.0.0.1/admin')).to be_nil
      expect(HTTParty).not_to have_received(:get)
    end

    it 'gives up after too many redirects' do
      allow(HTTParty).to receive(:get).and_return(response(302, location: 'https://a.example/again'))

      expect(checker.ssrf_safe_get('https://a.example/start')).to be_nil
      expect(HTTParty).to have_received(:get).exactly(SsrfProtection::SAFE_GET_MAX_REDIRECTS + 1).times
    end
  end
end
