# frozen_string_literal: true

require 'rails_helper'

# 受信した活動の形の扱い
# - 読めない活動は、個人のinboxでも共有inboxと同じく422で断る(5xxにすると、相手が同じものを送り直し続ける)
# - actor をオブジェクト(idを持つもの)で書いた活動も、actor をURIで書いた活動と同じに扱う
# - 受け取った文書をそのままジョブの引数にしない。Active Jobが使うキー(_aj_globalid など)を含む文書でも受け付ける
RSpec.describe 'Shapes of incoming activities', type: :request do
  let(:remote) { create(:actor, :remote) }
  let!(:local_actor) { create(:actor) }
  let(:verifier) { instance_double(HttpSignatureVerifier, verify!: true) }
  let(:headers) do
    { 'Content-Type' => 'application/activity+json',
      'Signature' => %(keyId="#{remote.ap_id}#main-key",algorithm="rsa-sha256",headers="(request-target) host date",signature="x") }
  end
  let(:inbox_path) { "/users/#{local_actor.username}/inbox" }

  before { allow(HttpSignatureVerifier).to receive(:new).and_return(verifier) }

  it 'refuses a body that is not JSON with 422 at the personal inbox, like the shared inbox' do
    [inbox_path, '/inbox'].each do |path|
      post path, params: '{"type": "Create",', headers: headers

      expect(response).to have_http_status(:unprocessable_content)
    end
  end

  it 'takes in a post from an actor written as an object, as coming from that actor' do
    create(:follow, :accepted, actor: local_actor, target_actor: remote)
    note_id = "#{remote.ap_id}/statuses/1"
    body = { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => "#{remote.ap_id}/activities/1",
             'type' => 'Create', 'actor' => { 'id' => remote.ap_id, 'type' => 'Person' },
             'object' => { 'id' => note_id, 'type' => 'Note', 'attributedTo' => remote.ap_id, 'content' => '<p>Hello</p>',
                           'published' => Time.current.iso8601, 'to' => ['https://www.w3.org/ns/activitystreams#Public'] } }

    post '/inbox', params: body.to_json, headers: headers

    expect(response).to have_http_status(:accepted)
    expect(ActivityPubObject.find_by(ap_id: note_id)&.actor).to eq(remote)
  end

  it 'accepts a boost by a followed account whose document has a key reserved by Active Job' do
    create(:follow, :accepted, actor: local_actor, target_actor: remote)
    boosted_uri = 'https://other.example/statuses/1'
    body = { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => "#{remote.ap_id}/activities/2",
             'type' => 'Announce', 'actor' => remote.ap_id, 'object' => boosted_uri,
             'to' => ['https://www.w3.org/ns/activitystreams#Public'], '_aj_globalid' => 'gid://letter/Actor/1' }

    expect do
      post '/inbox', params: body.to_json, headers: headers
    end.to have_enqueued_job(ReblogFetchJob).with({ 'id' => "#{remote.ap_id}/activities/2", 'object' => boosted_uri },
                                                  remote.id)

    expect(response).to have_http_status(:accepted)
  end

  it 'accepts a quote request whose document has a key reserved by Active Job' do
    quoted = create(:activity_pub_object, actor: local_actor)
    instrument = { 'id' => "#{remote.ap_id}/statuses/3", 'type' => 'Note', 'attributedTo' => remote.ap_id,
                   '_aj_symbol_keys' => [] }
    body = { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => "#{remote.ap_id}/activities/3",
             'type' => 'QuoteRequest', 'actor' => remote.ap_id, 'object' => quoted.ap_id, 'instrument' => instrument }

    expect do
      post inbox_path, params: body.to_json, headers: headers
    end.to have_enqueued_job(ProcessQuoteRequestJob)

    expect(response).to have_http_status(:accepted)
  end
end
