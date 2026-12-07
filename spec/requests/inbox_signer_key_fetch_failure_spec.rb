# frozen_string_literal: true

require 'rails_helper'

# 署名者の鍵(アクターの文書)を取りに行って取れなかった配送。相手のサーバの一時的な不調なら、署名が合うかどうかは
# まだ分からないので503で返して送り直してもらう(Mastodonと同じ)。アカウントが消えているなら、今までどおり401
RSpec.describe 'Deliveries whose signer\'s key has to be fetched', type: :request do
  let!(:owner) { create(:actor, username: 'owner', local: true) }
  let(:key) { OpenSSL::PKey::RSA.new(2048) }
  let(:signer_uri) { 'https://friend.example/users/mika' }
  let(:signer) { Struct.new(:ap_id).new(signer_uri) }
  let(:signer_document) do
    { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => signer_uri, 'type' => 'Person',
      'preferredUsername' => 'mika', 'inbox' => "#{signer_uri}/inbox",
      'publicKey' => { 'id' => "#{signer_uri}#main-key", 'owner' => signer_uri, 'publicKeyPem' => key.public_key.to_pem } }
  end
  let(:note_id) { 'https://friend.example/notes/1' }
  let(:create_note) do
    { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => "#{note_id}/activity", 'type' => 'Create',
      'actor' => signer_uri, 'to' => ['https://www.w3.org/ns/activitystreams#Public'], 'cc' => [owner.ap_id],
      'object' => { 'id' => note_id, 'type' => 'Note', 'attributedTo' => signer_uri, 'content' => '<p>Good morning</p>',
                    'published' => Time.now.utc.iso8601, 'to' => ['https://www.w3.org/ns/activitystreams#Public'],
                    'cc' => [owner.ap_id] } }
  end

  before do
    [HttpSignatureVerifier, ActivityPubHttpClient, ActorFetcher].each do |fetching|
      allow_any_instance_of(fetching).to receive(:validate_url_for_ssrf!).and_return(true)
    end
  end

  # 相手のサーバの答え。例外のクラスを渡すと、つながらなかったことにする
  def friend_server_answers(answer)
    if answer.is_a?(Class)
      allow(OutboundHttp).to receive(:get).and_raise(answer)
    else
      allow(OutboundHttp).to receive(:get).and_return(answer)
    end
  end

  def answer(code, document = nil)
    OutboundHttp::Response.new(code: code, body: document.to_json, headers: { 'Content-Type' => 'application/activity+json' })
  end

  def stored_note
    ActivityPubObject.find_by(ap_id: note_id)
  end

  it 'takes in the delivery when the key can be fetched' do
    friend_server_answers(answer(200, signer_document))

    deliver_signed(create_note, from: signer, key: key)

    expect(response).to have_http_status(:accepted)
    expect(stored_note).to have_attributes(actor: Actor.find_by(ap_id: signer_uri))
  end

  it 'answers 503 when the signer\'s server answers with a temporary error' do
    # 401 は、署名を付けて取り直しても断られたとき。Mastodon は 401 で返すが、letter は送り直してもらう
    [500, 502, 503, 429, 401].each do |code|
      friend_server_answers(answer(code))

      deliver_signed(create_note, from: signer, key: key)

      expect(response).to have_http_status(:service_unavailable), "answered #{response.status} to HTTP #{code}"
      expect(response.parsed_body['error']).to start_with('Failed to fetch remote data')
    end
    expect(stored_note).to be_nil
    expect(Actor.exists?(ap_id: signer_uri)).to be(false)
  end

  it 'answers 503 when the signer\'s server cannot be reached or does not answer in time' do
    [Net::OpenTimeout, Net::ReadTimeout, Errno::ECONNREFUSED, SocketError].each do |failure|
      friend_server_answers(failure)

      deliver_signed(create_note, from: signer, key: key)

      expect(response).to have_http_status(:service_unavailable), "answered #{response.status} to #{failure}"
      expect(response.parsed_body['error']).to start_with('Failed to fetch remote data')
    end
    expect(stored_note).to be_nil
  end

  it 'takes in the same delivery once the signer\'s server is back' do
    friend_server_answers(answer(503))
    deliver_signed(create_note, from: signer, key: key)
    friend_server_answers(answer(200, signer_document))

    deliver_signed(create_note, from: signer, key: key)

    expect(response).to have_http_status(:accepted)
    expect(stored_note).to be_present
  end

  it 'answers 503 to a delivery signed in the RFC 9421 form as well' do
    friend_server_answers(answer(503))
    body = create_note.to_json

    post '/inbox', params: body, headers: rfc9421_headers(path: '/inbox', body: body, actor: signer, key: key)

    expect(response).to have_http_status(:service_unavailable)
    expect(stored_note).to be_nil
  end

  it 'still answers 401 when the signer\'s account is gone, the server refuses, or the document has no key' do
    [answer(404), answer(410), answer(403), answer(501), answer(200, signer_document.except('publicKey'))].each do |gone|
      friend_server_answers(gone)

      deliver_signed(create_note, from: signer, key: key)

      expect(response).to have_http_status(:unauthorized), "answered #{response.status} to HTTP #{gone.code}"
      expect(response.parsed_body).to eq('error' => 'Signature verification failed')
    end
    expect(stored_note).to be_nil
  end

  it 'still answers 401 when the fetched key does not match the signature' do
    friend_server_answers(answer(200, signer_document))

    deliver_signed(create_note, from: signer, key: OpenSSL::PKey::RSA.new(2048))

    expect(response).to have_http_status(:unauthorized)
    expect(stored_note).to be_nil
  end

  context 'when the signer is known and its stored key no longer matches' do
    before do
      create(:actor, :remote, username: 'mika', domain: 'friend.example', ap_id: signer_uri, created_at: 2.days.ago)
    end

    it 'answers 503 while the new key cannot be fetched' do
      friend_server_answers(Net::ReadTimeout)

      deliver_signed(create_note, from: signer, key: key)

      expect(response).to have_http_status(:service_unavailable)
      expect(stored_note).to be_nil
    end

    it 'takes in the delivery when the new key can be fetched' do
      friend_server_answers(answer(200, signer_document))

      deliver_signed(create_note, from: signer, key: key)

      expect(response).to have_http_status(:accepted)
      expect(stored_note).to be_present
    end
  end

  it 'answers 503 when the key of the server that forwarded an activity cannot be fetched for now' do
    friend_server_answers(answer(503))
    forwarded = create_note.merge('actor' => 'https://origin.example/users/sora')

    deliver_signed(forwarded, from: signer, key: key)

    expect(response).to have_http_status(:service_unavailable)
    expect(stored_note).to be_nil
  end

  # keyId が「アクターのURI/main-key」のサーバ(GoToSocialなど)。本人の鍵かどうかは、アクターの文書で確かめる
  it 'answers 503 when it cannot tell whether a key under the actor\'s path is the actor\'s own' do
    friend_server_answers(answer(503))
    body = create_note.to_json
    headers = cavage_headers(path: '/inbox', body: body, actor: signer, key: key)
    headers['Signature'] = headers['Signature'].sub("#{signer_uri}#main-key", "#{signer_uri}/main-key")

    post '/inbox', params: body, headers: headers

    expect(response).to have_http_status(:service_unavailable)
    expect(stored_note).to be_nil
  end

  # リレーが自分の名義で送る活動などで、署名は確かめられたが送り主のアカウントが手元に無いとき
  it 'answers 503 when the signature is good but the sender\'s account cannot be fetched for now' do
    allow(HttpSignatureVerifier).to receive(:new).and_return(instance_double(HttpSignatureVerifier, verify!: true))
    friend_server_answers(answer(503))

    deliver_signed(create_note, from: signer, key: key)

    expect(response).to have_http_status(:service_unavailable)
    expect(stored_note).to be_nil
  end
end
