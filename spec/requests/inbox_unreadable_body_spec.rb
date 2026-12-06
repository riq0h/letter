# frozen_string_literal: true

require 'rails_helper'

# 読めない本文を送られたとき、個人のinboxも共有のinboxも、こちらの障害(500)ではなく422で返す。
# 送り主を取得できなかったときは、相手が送り直す401で返す
RSpec.describe 'Unreadable bodies sent to the inboxes', type: :request do
  let!(:owner) { create(:actor, username: 'owner', local: true) }
  let(:headers) { { 'CONTENT_TYPE' => 'application/activity+json' } }
  let(:stranger_uri) { 'https://remote.example/users/stranger' }
  let(:follow) do
    { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => "#{stranger_uri}/follows/1", 'type' => 'Follow',
      'actor' => stranger_uri, 'object' => owner.ap_id }
  end
  let(:signed_headers) do
    signature = %(keyId="#{stranger_uri}#main-key",algorithm="rsa-sha256",headers="(request-target) host date",signature="x")
    headers.merge('Signature' => signature)
  end

  context 'when the sender cannot be fetched' do
    before do
      allow(HttpSignatureVerifier).to receive(:new).and_return(instance_double(HttpSignatureVerifier, verify!: true))
      allow(ActivityPubHttpClient).to receive(:fetch_verified).and_return(nil)
      allow(ActorFetcher).to receive(:new).and_return(instance_double(ActorFetcher, fetch_and_create: nil))
    end

    it 'answers 401 on the personal inbox, so that the sender retries' do
      post "/users/#{owner.username}/inbox", params: follow.to_json, headers: signed_headers

      expect(response).to have_http_status(:unauthorized)
    end

    it 'answers 401 on the shared inbox, so that the sender retries' do
      post '/inbox', params: follow.to_json, headers: signed_headers

      expect(response).to have_http_status(:unauthorized)
    end
  end

  it 'answers 422 on the personal inbox' do
    post "/users/#{owner.username}/inbox", params: '{not json', headers: headers

    expect(response).to have_http_status(:unprocessable_content)
  end

  it 'answers 422 on the shared inbox' do
    post '/inbox', params: '{not json', headers: headers

    expect(response).to have_http_status(:unprocessable_content)
  end
end
