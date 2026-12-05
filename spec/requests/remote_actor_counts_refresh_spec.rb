# frozen_string_literal: true

require 'rails_helper'

# 他サーバのアカウントの投稿数・フォロー数・フォロワー数は、アカウントを登録・更新したときと
# プロフィールを開いたときに、ジョブで相手のコレクションから読む(表示や受信の処理の中では取りに行かない)
RSpec.describe 'Refreshing the counts of remote accounts', type: :request do
  include ActiveJob::TestHelper

  let(:actor_uri) { 'https://remote.example.com/users/alice' }
  let(:actor_data) do
    { 'id' => actor_uri, 'type' => 'Person', 'preferredUsername' => 'alice', 'name' => 'Alice',
      'inbox' => "#{actor_uri}/inbox", 'outbox' => "#{actor_uri}/outbox",
      'followers' => "#{actor_uri}/followers", 'following' => "#{actor_uri}/following",
      'publicKey' => { 'id' => "#{actor_uri}#main-key", 'owner' => actor_uri,
                       'publicKeyPem' => OpenSSL::PKey::RSA.new(2048).public_key.to_pem } }
  end

  before { allow(OutboundHttp).to receive(:get).and_raise(Errno::ECONNREFUSED) }

  describe 'when an account is registered or refreshed' do
    it 'queues the job from ActorFetcher#fetch_and_create' do
      fetcher = ActorFetcher.new
      allow(fetcher).to receive(:validate_url_for_ssrf!).and_return(true)
      allow(ActivityPubHttpClient).to receive(:fetch_verified).with(actor_uri).and_return(actor_data)

      actor = nil
      expect { actor = fetcher.fetch_and_create(actor_uri) }.to have_enqueued_job(FetchRemoteActorCountsJob)

      expect(actor).to be_persisted
      expect(FetchRemoteActorCountsJob).to have_been_enqueued.with(actor.id)
    end

    it 'queues the job from ActorFetcher#refresh' do
      actor = create(:actor, :remote, username: 'alice', ap_id: actor_uri)
      fetcher = ActorFetcher.new
      allow(fetcher).to receive(:validate_url_for_ssrf!).and_return(true)
      allow(ActivityPubHttpClient).to receive(:fetch_verified).with(actor_uri).and_return(actor_data)

      expect { fetcher.refresh(actor) }.to have_enqueued_job(FetchRemoteActorCountsJob).with(actor.id)
    end

    it 'queues the job from ActorCreationService' do
      actor = nil
      expect { actor = ActorCreationService.create_from_activitypub_data(actor_data) }
        .to have_enqueued_job(FetchRemoteActorCountsJob)

      expect(FetchRemoteActorCountsJob).to have_been_enqueued.with(actor.id)
    end

    it 'still registers the account when the job cannot be queued' do
      allow(FetchRemoteActorCountsJob).to receive(:perform_later).and_raise(ActiveRecord::StatementTimeout)

      expect(ActorCreationService.create_from_activitypub_data(actor_data)).to be_persisted
    end
  end

  describe 'when a profile update is received' do
    let(:remote) { create(:actor, :remote, username: 'alice', ap_id: actor_uri) }
    let(:verifier) { instance_double(HttpSignatureVerifier, verify!: true) }
    let(:headers) do
      { 'Content-Type' => 'application/activity+json',
        'Signature' => %(keyId="#{remote.ap_id}#main-key",algorithm="rsa-sha256",headers="(request-target) host date",signature="x") }
    end

    it 'queues the job without fetching anything while handling the inbox request' do
      allow(HttpSignatureVerifier).to receive(:new).and_return(verifier)
      body = { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => "#{actor_uri}#updates/1",
               'type' => 'Update', 'actor' => actor_uri, 'object' => actor_data }.to_json

      expect { post '/inbox', params: body, headers: headers }
        .to have_enqueued_job(FetchRemoteActorCountsJob).with(remote.id)

      expect(response).to have_http_status(:accepted)
      expect(OutboundHttp).not_to have_received(:get)
    end
  end

  describe 'GET /api/v1/accounts/:id' do
    let(:user) { create(:actor) }
    let(:application) do
      Doorkeeper::Application.create!(name: 'Test App', redirect_uri: 'https://localhost', confidential: false)
    end
    let(:access_token) do
      Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application,
                                      scopes: 'read', expires_in: 2.hours)
    end
    let(:auth) { { 'Authorization' => "Bearer #{access_token.token}" } }
    let(:remote) do
      create(:actor, :remote, username: 'alice', ap_id: actor_uri,
                              posts_count: 1200, following_count: 340, followers_count: 5600)
    end

    before { allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new) }

    it 'returns the stored numbers and queues one refresh without fetching in the request' do
      expect { get "/api/v1/accounts/#{remote.id}", headers: auth }
        .to have_enqueued_job(FetchRemoteActorCountsJob).with(remote.id)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include('statuses_count' => 1200, 'following_count' => 340,
                                              'followers_count' => 5600)
      expect(OutboundHttp).not_to have_received(:get)

      expect { get "/api/v1/accounts/#{remote.id}", headers: auth }.not_to have_enqueued_job(FetchRemoteActorCountsJob)
    end

    it 'does not queue a refresh for a local account' do
      expect { get "/api/v1/accounts/#{user.id}", headers: auth }.not_to have_enqueued_job(FetchRemoteActorCountsJob)
    end

    it 'does not queue a refresh without a login' do
      expect { get "/api/v1/accounts/#{remote.id}" }.not_to have_enqueued_job(FetchRemoteActorCountsJob)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include('statuses_count' => 1200)
    end

    it 'still shows the account when the job cannot be queued, and tries again the next time' do
      allow(FetchRemoteActorCountsJob).to receive(:perform_later).and_raise(ActiveRecord::StatementTimeout)
      get "/api/v1/accounts/#{remote.id}", headers: auth
      expect(response).to have_http_status(:ok)

      allow(FetchRemoteActorCountsJob).to receive(:perform_later).and_call_original
      expect { get "/api/v1/accounts/#{remote.id}", headers: auth }
        .to have_enqueued_job(FetchRemoteActorCountsJob).with(remote.id)
    end
  end

  describe 'GET /api/v1/accounts/lookup' do
    let(:user) { create(:actor) }
    let(:application) do
      Doorkeeper::Application.create!(name: 'Test App', redirect_uri: 'https://localhost', confidential: false)
    end
    let(:access_token) do
      Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application,
                                      scopes: 'read', expires_in: 2.hours)
    end
    let(:auth) { { 'Authorization' => "Bearer #{access_token.token}" } }
    let!(:remote) do
      create(:actor, :remote, username: 'alice', domain: 'remote.example.com', ap_id: actor_uri,
                              posts_count: 1200, following_count: 340, followers_count: 5600)
    end
    let(:acct) { 'alice@remote.example.com' }

    before { allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new) }

    it 'returns the stored numbers and queues one refresh, shared with GET /api/v1/accounts/:id' do
      expect { get '/api/v1/accounts/lookup', params: { acct: acct }, headers: auth }
        .to have_enqueued_job(FetchRemoteActorCountsJob).with(remote.id)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include('id' => remote.id.to_s, 'statuses_count' => 1200,
                                              'following_count' => 340, 'followers_count' => 5600)
      expect(OutboundHttp).not_to have_received(:get)

      expect do
        get '/api/v1/accounts/lookup', params: { acct: acct }, headers: auth
        get "/api/v1/accounts/#{remote.id}", headers: auth
      end.not_to have_enqueued_job(FetchRemoteActorCountsJob)
    end

    it 'does not queue a refresh without a login' do
      expect { get '/api/v1/accounts/lookup', params: { acct: acct } }
        .not_to have_enqueued_job(FetchRemoteActorCountsJob)

      expect(response).to have_http_status(:ok)
    end
  end
end
