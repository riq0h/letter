# frozen_string_literal: true

require 'rails_helper'

# 転送・リレー経由の活動の作者(actor)は、受信の処理の中では取りに行かない。
# ブロックは、手元にある作者ならアカウントで、無い作者は作者のURIのホストのドメインで確かめる
RSpec.describe 'Forwarded activities from authors this server may not know', type: :request do
  include ActiveJob::TestHelper

  let!(:local_actor) { create(:actor) }
  let(:forwarder_uri) { 'https://forwarder.example/users/bob' }
  let(:author_uri) { 'https://author.example/users/alice' }
  let(:note_uri) { 'https://author.example/notes/1' }
  let(:verifier) { instance_double(HttpSignatureVerifier, verify!: true) }
  let(:fetcher) { instance_double(ActorFetcher, fetch_and_create: nil) }
  let(:headers) do
    { 'Content-Type' => 'application/activity+json',
      'Signature' => %(keyId="#{forwarder_uri}#main-key",algorithm="rsa-sha256",headers="(request-target) host date",signature="x") }
  end

  before do
    allow(HttpSignatureVerifier).to receive(:new).and_return(verifier)
    allow(ActorFetcher).to receive(:new).and_return(fetcher)
  end

  def forwarded_create
    { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => "#{note_uri}/activity", 'type' => 'Create',
      'actor' => author_uri,
      'object' => { 'id' => note_uri, 'type' => 'Note', 'attributedTo' => author_uri, 'content' => '<p>hi</p>' } }.to_json
  end

  %w[/inbox personal].each do |inbox|
    context "when delivered to #{inbox == '/inbox' ? 'the shared inbox' : 'the personal inbox'}" do
      let(:path) { inbox == '/inbox' ? '/inbox' : "/users/#{local_actor.username}/inbox" }
      # 共有inboxは、リレーなどが配送の失敗と数えないよう202で受けて捨てる。個人のinboxは403で断る
      let(:blocked_status) { inbox == '/inbox' ? :accepted : :forbidden }

      it 'fetches the post in a job without fetching an unknown author during the request' do
        expect do
          post path, params: forwarded_create, headers: headers
        end.to have_enqueued_job(FetchForwardedObjectJob).with(note_uri, author_uri, nil)

        expect(response).to have_http_status(:accepted)
        expect(fetcher).not_to have_received(:fetch_and_create)
        expect(Actor.exists?(ap_id: author_uri)).to be(false)
      end

      it 'does not take it when the domain of an unknown author is blocked' do
        create(:domain_block, actor: local_actor, domain: 'author.example')

        expect do
          post path, params: forwarded_create, headers: headers
        end.not_to have_enqueued_job(FetchForwardedObjectJob)

        expect(response).to have_http_status(blocked_status)
        expect(fetcher).not_to have_received(:fetch_and_create)
      end

      it 'does not take it when a known author is blocked' do
        author = create(:actor, :remote, domain: 'author.example', ap_id: author_uri)
        create(:block, actor: local_actor, target_actor: author)

        expect do
          post path, params: forwarded_create, headers: headers
        end.not_to have_enqueued_job(FetchForwardedObjectJob)

        expect(response).to have_http_status(blocked_status)
      end

      it 'does not queue a fetch for a post this server already has' do
        author = create(:actor, :remote, domain: 'author.example', ap_id: author_uri)
        create(:activity_pub_object, :remote, actor: author, ap_id: note_uri)

        expect do
          post path, params: forwarded_create, headers: headers
        end.not_to have_enqueued_job(FetchForwardedObjectJob)

        expect(response).to have_http_status(:accepted)
      end
    end
  end
end
