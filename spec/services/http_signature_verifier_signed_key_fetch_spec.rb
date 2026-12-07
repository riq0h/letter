# frozen_string_literal: true

require 'rails_helper'

# 署名検証用の鍵(アクター文書)の取得
RSpec.describe HttpSignatureVerifier do
  let(:verifier) { described_class.new(method: 'POST', path: '/inbox', headers: {}, body: '') }
  let(:actor_uri) { 'https://origin.example/users/alice' }
  let(:actor_document) { { 'id' => actor_uri, 'type' => 'Person' } }

  before do
    allow_any_instance_of(described_class).to receive(:validate_url_for_ssrf!).and_return(true)
    allow_any_instance_of(ActivityPubHttpClient).to receive(:validate_url_for_ssrf!).and_return(true)
  end

  def response(code, body = {}, content_type = 'application/activity+json')
    OutboundHttp::Response.new(code: code, body: body.to_json, headers: { 'Content-Type' => content_type })
  end

  def redirect_to(location)
    OutboundHttp::Response.new(code: 302, headers: { 'Location' => location })
  end

  def origin_answers(url, answer)
    allow(OutboundHttp).to receive(:get).with(url, anything).and_return(answer)
  end

  it 'retries with a signed request when the server requires signed account fetches (401)' do
    create(:actor, local: true)
    allow(OutboundHttp).to receive(:get) do |_url, **options|
      options[:headers].key?('Signature') ? response(200, actor_document) : response(401)
    end

    expect(verifier.send(:fetch_actor_data, actor_uri)).to include('id' => actor_uri)
  end

  it 'follows a redirect to the actor document on the same server' do
    canonical = 'https://origin.example/ap/users/alice'
    origin_answers(actor_uri, redirect_to('/ap/users/alice'))
    origin_answers(canonical, response(200, 'id' => canonical, 'type' => 'Person'))

    expect(verifier.send(:fetch_actor_data, actor_uri)).to include('id' => canonical)
  end

  it 'fetches an actor whose id has a query string with that query' do
    blog_actor = 'https://blog.example/?author=1'
    origin_answers(blog_actor, response(200, 'id' => blog_actor, 'type' => 'Person'))

    expect(verifier.send(:fetch_actor_data, blog_actor)).to include('id' => blog_actor)
  end

  it 'rejects a redirect to another server whose document claims the requested id' do
    origin_answers(actor_uri, redirect_to('https://attacker.example/doc'))
    origin_answers('https://attacker.example/doc', response(200, actor_document))

    expect { verifier.send(:fetch_actor_data, actor_uri) }.to raise_error(ActivityPub::SignatureError)
  end

  it 'does not follow a redirect to an internal address' do
    allow_any_instance_of(ActivityPubHttpClient).to receive(:validate_url_for_ssrf!) { |_client, url| url.exclude?('127.0.0.1') }
    origin_answers(actor_uri, redirect_to('http://127.0.0.1:3000/users/alice'))

    expect { verifier.send(:fetch_actor_data, actor_uri) }.to raise_error(ActivityPub::SignatureError)
    expect(OutboundHttp).to have_received(:get).once
  end

  it 'rejects an actor document whose id is on another host' do
    origin_answers(actor_uri, response(200, 'id' => 'https://attacker.example/users/a'))
    origin_answers('https://attacker.example/users/a', response(200, 'id' => 'https://attacker.example/users/a'))

    expect { verifier.send(:fetch_actor_data, actor_uri) }.to raise_error(ActivityPub::SignatureError, /not on the host/)
  end

  it 'rejects an actor document that is not served as ActivityPub' do
    origin_answers(actor_uri, response(200, actor_document, 'application/json'))

    expect { verifier.send(:fetch_actor_data, actor_uri) }.to raise_error(ActivityPub::SignatureError)
  end

  it 'still reports the HTTP status when the actor is gone' do
    origin_answers(actor_uri, response(410))

    expect { verifier.send(:fetch_actor_data, actor_uri) }.to raise_error(ActivityPub::SignatureError, /HTTP 410/)
  end

  it 'treats a key that cannot be fetched as a failed verification, not as an error of this server' do
    allow(verifier).to receive_messages(parse_signature_header: { 'keyId' => "#{actor_uri}#main-key", 'headers' => 'date',
                                                                  'signature' => 'x' },
                                        signature_strong_enough?: true, validate_date_header: true,
                                        verify_digest_header: true)
    origin_answers(actor_uri, response(404))
    allow(Rails.logger).to receive(:warn)
    allow(Rails.logger).to receive(:error)

    expect(verifier.verify!(actor_uri)).to be(false)
    expect(Rails.logger).to have_received(:warn).with(/HTTP 404/)
    expect(Rails.logger).not_to have_received(:error)
  end

  it 'registers the account of a relay, which has no outbox' do
    key = OpenSSL::PKey::RSA.new(2048)
    relay_actor = { 'id' => actor_uri, 'type' => 'Service', 'preferredUsername' => 'relay',
                    'inbox' => 'https://origin.example/inbox',
                    'publicKey' => { 'id' => "#{actor_uri}#main-key", 'owner' => actor_uri,
                                     'publicKeyPem' => key.public_key.to_pem } }
    origin_answers(actor_uri, response(200, relay_actor))

    expect(verifier.send(:fetch_actor_public_key, actor_uri)).to be_present
    expect(Actor.find_by(ap_id: actor_uri)).to have_attributes(inbox_url: 'https://origin.example/inbox', outbox_url: '',
                                                               actor_type: 'Service')
  end
end
