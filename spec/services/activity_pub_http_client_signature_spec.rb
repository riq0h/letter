# frozen_string_literal: true

require 'rails_helper'

RSpec.describe ActivityPubHttpClient do
  let(:client) { described_class.new }

  def fake_response(code:, headers: {}, body: '')
    instance_double(OutboundHttp::Response, code: code, headers: headers,
                                            success?: (200..299).cover?(code), body: body)
  end

  describe '#fetch_object when the redirects never end' do
    it 'returns nil without raising through the generic error path' do
      endless = fake_response(code: 302, headers: { 'location' => 'https://remote.example.com/notes/1' })
      allow(client).to receive(:validate_url_for_ssrf!).and_return(true)
      allow(OutboundHttp).to receive(:get).and_return(endless)
      allow(Rails.logger).to receive(:error)

      expect(client.fetch_object('https://remote.example.com/notes/1')).to be_nil
      expect(Rails.logger).not_to have_received(:error)
    end
  end

  describe '#fetch_object for an ordinary web page' do
    # 署名付きの取り直しは Actor.find_by(local: true) で署名する
    before { create(:actor, local: true) }

    it 'returns nil without logging an error after the signed retry also gets the page' do
      page = fake_response(code: 200, headers: { 'content-type' => 'text/html; charset=utf-8' },
                           body: '<!DOCTYPE html><html><body>article</body></html>')
      allow(client).to receive(:validate_url_for_ssrf!).and_return(true)
      allow(OutboundHttp).to receive(:get).and_return(page)
      allow(Rails.logger).to receive(:error)

      expect(client.fetch_object('https://web.example/articles/1')).to be_nil
      expect(OutboundHttp).to have_received(:get).twice
      expect(Rails.logger).not_to have_received(:error)
    end
  end

  describe '#fetch_object from a server that may ask for a signature' do
    let(:uri) { 'https://closed.example/users/kai' }
    let(:requests) { [] }
    let(:document) do
      OutboundHttp::Response.new(code: 200, headers: { 'Content-Type' => 'application/activity+json' },
                                 body: { 'id' => uri, 'type' => 'Person' }.to_json)
    end

    before do
      # 署名付きの取り直しは Actor.find_by(local: true) で署名する
      create(:actor, local: true)
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
      allow(client).to receive(:validate_url_for_ssrf!).and_return(true)
    end

    # 署名の無い要求には unsigned を、署名のある要求には signed を答えるサーバ
    def server_answers(unsigned:, signed:)
      allow(OutboundHttp).to receive(:get) do |_url, headers:, **|
        kind = headers.key?('Signature') ? :signed : :unsigned
        requests << kind
        kind == :signed ? signed : unsigned
      end
    end

    [401, 403].each do |code|
      it "asks again with a signature when the unsigned request is answered with #{code}" do
        server_answers(unsigned: OutboundHttp::Response.new(code: code), signed: document)

        expect(client.fetch_object(uri)).to include('type' => 'Person')
        expect(requests).to eq(%i[unsigned signed])
      end
    end

    # 署名の無い要求に、401/403ではなく500を答えるサーバがある
    it 'asks again with a signature after a 500, and signs from the first request the next time' do
      server_answers(unsigned: OutboundHttp::Response.new(code: 500), signed: document)

      expect(client.fetch_object(uri)).to include('type' => 'Person')
      expect(requests).to eq(%i[unsigned signed])

      requests.clear
      expect(client.fetch_object('https://closed.example/users/noa')).to include('type' => 'Person')
      expect(requests).to eq(%i[signed])
    end

    it 'keeps asking without a signature after a 500 that a signature did not help (transient 500)' do
      failure = OutboundHttp::Response.new(code: 500)
      server_answers(unsigned: failure, signed: failure)

      expect(client.fetch_object(uri)).to be_nil
      expect(requests).to eq(%i[unsigned signed])

      requests.clear
      client.fetch_object('https://closed.example/users/noa')
      expect(requests.first).to eq(:unsigned)
    end

    it 'does not ask again with a signature after a 404' do
      server_answers(unsigned: OutboundHttp::Response.new(code: 404), signed: document)

      expect(client.fetch_object(uri)).to be_nil
      expect(requests).to eq(%i[unsigned])
    end

    it 'returns a JSON document that is served without a signature, with one request' do
      server_answers(unsigned: document, signed: document)

      expect(client.fetch_object(uri)).to include('id' => uri)
      expect(requests).to eq(%i[unsigned])
    end
  end

  describe 'reading documents from other servers' do
    let(:uri) { 'https://origin.example:8443/users/alice?page=1' }
    let(:document) do
      OutboundHttp::Response.new(code: 200, headers: { 'Content-Type' => 'application/activity+json' },
                                 body: { 'id' => uri }.to_json)
    end

    before { allow(client).to receive(:validate_url_for_ssrf!).and_return(true) }

    it 'reads at most 2 MB of a document' do
      allow(OutboundHttp).to receive(:get).and_return(document)

      client.fetch_object(uri)

      expect(OutboundHttp).to have_received(:get).with(uri, hash_including(max_body_size: 2.megabytes))
    end

    it 'gives up on a document over the limit, with or without a signature' do
      allow(OutboundHttp).to receive(:get).and_raise(OutboundHttp::BodyTooLargeError, 'Body size exceeds limit of 2097152')

      expect(client.fetch_object(uri)).to be_nil
      expect(client.fetch_object(uri, signing_actor: create(:actor, local: true))).to be_nil
    end

    it 'signs and sends the host with its port when the port is not the default one' do
      signer = create(:actor, local: true)
      sent = nil
      allow(OutboundHttp).to receive(:get) do |_uri, **options|
        sent = options[:headers]
        document
      end

      client.fetch_object(uri, signing_actor: signer)

      expect(sent['Host']).to eq('origin.example:8443')
      signature = sent['Signature'][/signature="([^"]+)"/, 1]
      signing_string = ['(request-target): get /users/alice?page=1', 'host: origin.example:8443', "date: #{sent['Date']}"].join("\n")
      expect(signer.private_key_object.public_key.verify(OpenSSL::Digest.new('SHA256'), Base64.decode64(signature), signing_string))
        .to be(true)
    end

    # 途中のCDNが Accept を書き換えても署名が合うよう、Accept は送るが署名の対象にしない(Mastodonと同じ)
    it 'sends the Accept header without signing it, so that a signed request still verifies after a CDN rewrites Accept' do
      signer = create(:actor, local: true)
      sent = nil
      allow(OutboundHttp).to receive(:get) do |_uri, **options|
        sent = options[:headers]
        document
      end

      client.fetch_object(uri, signing_actor: signer)

      expect(sent['Accept']).to eq(described_class::ACCEPT_HEADERS)
      expect(sent['Signature']).to include('headers="(request-target) host date"')
      # 受け取った側は、書き換えられた Accept のまま、署名に並んだヘッダだけで検証する
      received = sent.merge('Accept' => '*/*')
      verifier = HttpSignatureVerifier.new(method: 'GET', path: '/users/alice?page=1', headers: received, body: '')
      expect(verifier.verify!(signer.ap_id)).to be(true)
    end
  end
end
