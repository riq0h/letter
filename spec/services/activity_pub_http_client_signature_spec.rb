# frozen_string_literal: true

require 'rails_helper'

RSpec.describe ActivityPubHttpClient do
  let(:client) { described_class.new }

  def fake_response(code:, headers: {}, body: '')
    instance_double(OutboundHttp::Response, code: code, headers: headers,
                                            success?: (200..299).cover?(code), body: body)
  end

  describe '#fetch_object when the unsigned request yields no response' do
    # リダイレクト上限超過・リダイレクト先のSSRF拒否でnilが返るケース
    it 'returns nil without raising through the generic error path' do
      allow(client).to receive_messages(validate_url_for_ssrf!: true, attempt_unsigned_request: nil)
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

  describe '#requires_signature?' do
    it 'treats 401/403 as requiring a signature' do
      expect(client.send(:requires_signature?, fake_response(code: 401))).to be true
      expect(client.send(:requires_signature?, fake_response(code: 403))).to be true
    end

    it 'treats 500 as requiring a signature (Threads returns 500 for unsigned authorized-fetch)' do
      expect(client.send(:requires_signature?, fake_response(code: 500))).to be true
    end

    it 'does not treat 404 as requiring a signature' do
      expect(client.send(:requires_signature?, fake_response(code: 404))).to be false
    end

    it 'does not treat a successful JSON response as requiring a signature' do
      resp = fake_response(code: 200, headers: { 'content-type' => 'application/activity+json' }, body: '{}')
      expect(client.send(:requires_signature?, resp)).to be false
    end
  end

  describe '#handle_signature_requirement' do
    # handle_signature_requirement は Actor.find_by(local: true) を署名用に使う
    before { create(:actor, local: true) }

    it 'learns the domain only when the signed retry succeeds' do
      allow(client).to receive(:fetch_with_signature).and_return({ 'type' => 'Person' })
      expect(client).to receive(:learn_signature_requirement).with('threads.example')

      result = client.send(:handle_signature_requirement,
                           'https://threads.example/ap/users/1/', 'threads.example', fake_response(code: 500), 10)
      expect(result).to eq({ 'type' => 'Person' })
    end

    it 'does not learn when the signed retry also fails (transient 500)' do
      allow(client).to receive(:fetch_with_signature).and_return(nil)
      expect(client).not_to receive(:learn_signature_requirement)

      result = client.send(:handle_signature_requirement,
                           'https://example.com/actor', 'example.com', fake_response(code: 500), 10)
      expect(result).to be_nil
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
      signing_string = ['(request-target): get /users/alice?page=1', 'host: origin.example:8443', "date: #{sent['Date']}",
                        "accept: #{described_class::ACCEPT_HEADERS}"].join("\n")
      expect(signer.private_key_object.public_key.verify(OpenSSL::Digest.new('SHA256'), Base64.decode64(signature), signing_string))
        .to be(true)
    end
  end
end
