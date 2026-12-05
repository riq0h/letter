# frozen_string_literal: true

require 'rails_helper'

# 署名付きのGET・POSTは、クエリ文字列も (request-target) に含め、実際に送るリクエストとそろえる(Mastodonと同じ)。
# 送る側(ActivitySender)に、取得の側(ActivityPubHttpClient・HttpSignatureVerifier)の同じ規則もまとめて確かめる
RSpec.describe ActivitySender do
  let(:actor) { create(:actor) }

  def signature_params(header)
    header.scan(/(\w+)="([^"]*)"/).to_h
  end

  def signed_by_actor?(signing_string, signature)
    OpenSSL::PKey::RSA.new(actor.public_key).verify(OpenSSL::Digest.new('SHA256'), Base64.decode64(signature), signing_string)
  end

  it 'signs the path and the query of a GET, as it is sent' do
    url = 'https://remote.example/users/kai/outbox?page=true&min_id=10'
    headers = ActivityPubHttpClient.new.send(:signed_get_headers, url, actor)
    signing_string = [
      '(request-target): get /users/kai/outbox?page=true&min_id=10',
      'host: remote.example',
      "date: #{headers['Date']}",
      "accept: #{ActivityPubHttpClient::ACCEPT_HEADERS}"
    ].join("\n")

    expect(signed_by_actor?(signing_string, signature_params(headers['Signature'])['signature'])).to be(true)
  end

  def deliver_to(inbox)
    sender = described_class.new
    sent = nil
    allow(sender).to receive(:validate_url_for_ssrf!).and_return(true)
    allow(OutboundHttp).to receive(:request) do |method, url, **options|
      sent = { method: method, url: url, **options }
      OutboundHttp::Response.new(code: 202, message: 'Accepted')
    end

    result = sender.send_activity(activity: { 'type' => 'Create', 'id' => 'https://test.example/activities/1' },
                                  target_inbox: inbox, signing_actor: actor)
    [result, sent]
  end

  it 'posts to the inbox with its query, the same request target it signs' do
    result, sent = deliver_to('https://blog.example/?rest_route=/activitypub/1.0/actors/1/inbox')

    expect(result).to include(success: true, code: 202)
    expect(sent).to include(method: :post, url: 'https://blog.example/?rest_route=/activitypub/1.0/actors/1/inbox')
    expect(sent[:headers]['Host']).to eq('blog.example')
    signing_string = ['(request-target): post /?rest_route=/activitypub/1.0/actors/1/inbox', 'host: blog.example',
                      "date: #{sent[:headers]['Date']}", "digest: #{sent[:headers]['Digest']}",
                      'content-type: application/activity+json'].join("\n")
    expect(signed_by_actor?(signing_string, signature_params(sent[:headers]['Signature'])['signature'])).to be(true)
  end

  it 'sends and signs the Host header with the port of an inbox on a non-default port' do
    _result, sent = deliver_to('https://remote.example:8443/inbox')

    expect(sent[:headers]['Host']).to eq('remote.example:8443')
    signing_string = ['(request-target): post /inbox', 'host: remote.example:8443',
                      "date: #{sent[:headers]['Date']}", "digest: #{sent[:headers]['Digest']}",
                      'content-type: application/activity+json'].join("\n")
    expect(signed_by_actor?(signing_string, signature_params(sent[:headers]['Signature'])['signature'])).to be(true)
  end

  it 'reads only the beginning of the answer of the inbox' do
    _result, sent = deliver_to('https://remote.example/inbox')

    expect(sent).to include(max_body_size: 4.kilobytes, truncate: true)
  end

  it 'reports a failed delivery with the beginning of a binary answer' do
    sender = described_class.new
    allow(sender).to receive(:validate_url_for_ssrf!).and_return(true)
    allow(OutboundHttp).to receive(:request)
      .and_return(OutboundHttp::Response.new(code: 500, body: "\xFF\xFEerror".b, headers: { 'Content-Type' => 'text/plain' }))

    result = sender.send_activity(activity: { 'type' => 'Create' }, target_inbox: 'https://remote.example/inbox', signing_actor: actor)

    expect(result).to include(success: false, code: 500, error: '500 - ??error')
  end

  it 'does not deliver to an inbox whose name resolves to an internal address at connection time' do
    sender = described_class.new
    allow(sender).to receive(:validate_url_for_ssrf!).and_return(true)
    allow(Resolv).to receive(:getaddresses).and_return(['10.0.0.5'])
    allow(Net::HTTP).to receive(:new)

    result = sender.send_activity(activity: { 'type' => 'Create' }, target_inbox: 'https://rebind.example/inbox', signing_actor: actor)

    expect(result).to include(success: false)
    expect(Net::HTTP).not_to have_received(:new)
  end
end
