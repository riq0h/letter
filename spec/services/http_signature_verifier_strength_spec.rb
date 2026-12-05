# frozen_string_literal: true

require 'rails_helper'

# 署名が守っている範囲の確認。時刻・宛先・本文のダイジェストが署名の対象に入っていない署名は、
# 鍵が正しくても受け付けない(MastodonのSignedRequestのverify_signature_strength!にあたる)
RSpec.describe HttpSignatureVerifier do
  let(:keypair) { OpenSSL::PKey::RSA.new(2048) }
  let(:actor) do
    create(:actor, :remote, ap_id: 'https://remote.example.com/users/signer', public_key: keypair.public_key.to_pem)
  end
  let(:path) { '/users/testuser/inbox' }
  let(:body) { '{"type":"Create","id":"https://remote.example.com/activities/1"}' }
  let(:date) { Time.now.utc.httpdate }
  let(:digest) { "SHA-256=#{Base64.strict_encode64(OpenSSL::Digest::SHA256.digest(body))}" }

  def sign(string)
    Base64.strict_encode64(keypair.sign(OpenSSL::Digest.new('SHA256'), string))
  end

  def verify(headers, method: 'POST', body: self.body)
    described_class.new(method: method, path: path, headers: headers, body: body).verify!(actor.ap_id)
  end

  describe 'draft signatures' do
    let(:lines) do
      { '(request-target)' => "(request-target): post #{path}", 'host' => 'host: test.example.com',
        'date' => "date: #{date}", 'digest' => "digest: #{digest}" }
    end

    def draft_headers(signed, extra = {})
      signature = sign(lines.values_at(*signed).join("\n"))
      {
        'Signature' => %(keyId="#{actor.ap_id}#main-key",algorithm="rsa-sha256",) +
          %(headers="#{signed.join(' ')}",signature="#{signature}"),
        'Date' => date, 'Digest' => digest, 'Host' => 'test.example.com'
      }.merge(extra)
    end

    it 'accepts a POST that signs the target, host, date and digest' do
      expect(verify(draft_headers(%w[(request-target) host date digest]))).to be true
    end

    it 'rejects a POST whose digest is not signed' do
      expect(verify(draft_headers(%w[(request-target) host date]))).to be false
    end

    it 'rejects a signature that covers neither the date nor (created)' do
      expect(verify(draft_headers(%w[(request-target) host digest]))).to be false
    end

    it 'rejects a GET whose host is not signed' do
      lines['(request-target)'] = "(request-target): get #{path}"

      expect(verify(draft_headers(%w[(request-target) date]).except('Digest'), method: 'GET', body: '')).to be false
    end

    it 'accepts a GET that signs the target, host and date' do
      lines['(request-target)'] = "(request-target): get #{path}"

      expect(verify(draft_headers(%w[(request-target) host date]).except('Digest'), method: 'GET', body: '')).to be true
    end

    it 'takes the time from the signed Date header, not from an unsigned created parameter' do
      headers = draft_headers(%w[(request-target) host date digest])
      headers['Signature'] = headers['Signature'].sub('algorithm="rsa-sha256",', %(algorithm="hs2019",created=#{3.days.ago.to_i},))

      expect(verify(headers)).to be true
    end

    it 'logs why the signature was rejected' do
      allow(Rails.logger).to receive(:warn)

      verify(draft_headers(%w[(request-target) host date]))

      expect(Rails.logger).to have_received(:warn).with(/Digest header must be signed/)
    end

    it 'reads the algorithm name of the Digest header without regard to case' do
      value = digest.sub('SHA-256=', 'sha-256=')
      lines['digest'] = "digest: #{value}"

      expect(verify(draft_headers(%w[(request-target) host date digest], 'Digest' => value))).to be true
    end

    it 'finds the SHA-256 value among several digests' do
      value = "SHA-512=#{Base64.strict_encode64(OpenSSL::Digest::SHA512.digest(body))},#{digest}"
      lines['digest'] = "digest: #{value}"

      expect(verify(draft_headers(%w[(request-target) host date digest], 'Digest' => value))).to be true
    end

    it 'rejects a Digest header that does not match the body' do
      value = "SHA-256=#{Base64.strict_encode64(OpenSSL::Digest.digest('SHA256', 'another body'))}"
      lines['digest'] = "digest: #{value}"

      expect(verify(draft_headers(%w[(request-target) host date digest], 'Digest' => value))).to be false
    end
  end

  describe 'RFC 9421 signatures' do
    let(:content_digest) { "sha-256=:#{Base64.strict_encode64(OpenSSL::Digest::SHA256.digest(body))}:" }
    let(:values) do
      { '@method' => 'POST', '@target-uri' => "#{Rails.application.config.activitypub.base_url}#{path}",
        '@path' => path, '@authority' => Rails.application.config.activitypub.domain,
        'content-digest' => content_digest }
    end

    def rfc9421_headers(components, created: ";created=#{Time.current.to_i}")
      list = components.map { |c| %("#{c}") }.join(' ')
      params_raw = %((#{list})#{created};keyid="#{actor.ap_id}#main-key";alg="rsa-v1_5-sha256")
      base = components.map { |c| %("#{c}": #{values.fetch(c)}) }
      base << %("@signature-params": #{params_raw})
      {
        'Signature-Input' => "sig1=#{params_raw}",
        'Signature' => "sig1=:#{sign(base.join("\n"))}:",
        'Content-Digest' => content_digest
      }
    end

    it 'accepts a POST that signs the method, target and content digest' do
      expect(verify(rfc9421_headers(%w[@method @target-uri content-digest]))).to be true
    end

    it 'accepts @path as the target' do
      expect(verify(rfc9421_headers(%w[@method @path @authority content-digest]))).to be true
    end

    it 'rejects a POST whose content digest is not signed' do
      expect(verify(rfc9421_headers(%w[@method @target-uri]))).to be false
    end

    it 'rejects a signature that does not cover the target' do
      expect(verify(rfc9421_headers(%w[@method @authority content-digest]))).to be false
    end

    it 'rejects a signature without the created parameter' do
      expect(verify(rfc9421_headers(%w[@method @target-uri content-digest], created: ''))).to be false
    end
  end
end
