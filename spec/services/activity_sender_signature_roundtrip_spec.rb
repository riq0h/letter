# frozen_string_literal: true

require 'rails_helper'

# 配送で送るリクエストを、受信側の検証(HttpSignatureVerifier。Mastodonと同じ規則)にそのまま通す。
# 送るヘッダー・本文・パスのどれかが署名と食い違えば、相手のサーバはすべての配送を401で断る
RSpec.describe ActivitySender do
  let(:sender_actor) { create(:actor, local: true) }
  let(:activity) do
    { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => "#{sender_actor.ap_id}#likes/1", 'type' => 'Like',
      'actor' => sender_actor.ap_id, 'object' => 'https://far.example/notes/1', 'content' => 'こんにちは' }
  end

  # 送ったリクエスト(送り先・ヘッダー・本文)を捕まえる
  def capture_delivery(inbox)
    sent = nil
    allow(Resolv).to receive(:getaddresses).and_return(['93.184.216.34'])
    allow(OutboundHttp).to receive(:request) do |method, url, headers:, body:, **|
      sent = { method: method, url: url, headers: headers, body: body }
      OutboundHttp::Response.new(code: 202)
    end

    result = described_class.new.send_activity(activity: activity, target_inbox: inbox, signing_actor: sender_actor)
    expect(result).to include(success: true)
    sent
  end

  def verified?(sent, body: sent[:body], path: URI(sent[:url]).request_uri, headers: sent[:headers])
    HttpSignatureVerifier.new(method: sent[:method].to_s, path: path, headers: headers, body: body).verify!(sender_actor.ap_id)
  end

  it 'sends a request that the receiving side accepts as signed by the actor' do
    sent = capture_delivery('https://far.example/users/noa/inbox')

    expect(sent[:method]).to eq(:post)
    expect(JSON.parse(sent[:body])).to eq(activity)
    expect(sent[:headers]).to include('Content-Type' => 'application/activity+json', 'Host' => 'far.example')
    expect(sent[:headers]['Signature']).to include(%(keyId="#{sender_actor.ap_id}#main-key"))
    expect(verified?(sent)).to be(true)
  end

  it 'signs the inbox with a query and a port as they are requested' do
    sent = capture_delivery('https://far.example:8443/index.php?rest_route=/inbox')

    expect(verified?(sent)).to be(true)
  end

  it 'covers the body, the inbox path, the host and the date with the signature' do
    sent = capture_delivery('https://far.example/users/noa/inbox')

    expect(verified?(sent, body: sent[:body].sub('Like', 'Follow'))).to be(false)
    expect(verified?(sent, path: '/users/rin/inbox')).to be(false)
    expect(verified?(sent, headers: sent[:headers].merge('Host' => 'other.example'))).to be(false)
    expect(verified?(sent, headers: sent[:headers].merge('Date' => 1.minute.ago.httpdate))).to be(false)
  end
end
