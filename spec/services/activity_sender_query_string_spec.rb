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

  it 'posts to the inbox with its query, the same request target it signs' do
    sender = described_class.new
    sent = nil
    allow(sender).to receive(:validate_url_for_ssrf!).and_return(true)
    allow_any_instance_of(Net::HTTP).to receive(:request) do |_http, request|
      sent = request
      Net::HTTPAccepted.new('1.1', '202', 'Accepted')
    end

    sender.send_activity(activity: { 'type' => 'Create', 'id' => 'https://test.example/activities/1' },
                         target_inbox: 'https://blog.example/?rest_route=/activitypub/1.0/actors/1/inbox',
                         signing_actor: actor)

    expect(sent.path).to eq('/?rest_route=/activitypub/1.0/actors/1/inbox')
    expect(sent['Signature']).to be_present
  end

  it 'fetches an actor whose id has a query string with that query' do
    verifier = HttpSignatureVerifier.new(method: 'POST', path: '/inbox', headers: {}, body: '')

    request = verifier.send(:build_actor_request, URI('https://blog.example/?author=1'))

    expect(request.path).to eq('/?author=1')
  end
end
