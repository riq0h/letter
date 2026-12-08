# frozen_string_literal: true

require 'rails_helper'

# コレクション(Mastodon 4.6)のAPI。letterでは作れないので、返せるのは他サーバの人のコレクションのうち、
# 同意して載っているものだけ。作る・編集する・消すは、分かる言葉の422で断る
RSpec.describe 'Collections API', type: :request do
  include ActiveJob::TestHelper

  let(:owner) { create(:actor, username: 'owner') }
  let(:curator) { create(:actor, :remote) }
  let(:collection_uri) { 'https://remote.example.com/ap/users/1/collections/7' }
  let(:auth) { bearer_headers_for(owner) }
  let(:document) do
    { 'id' => collection_uri, 'type' => 'FeaturedCollection', 'attributedTo' => curator.ap_id,
      'name' => 'Good people', 'summaryMap' => { 'en' => '<p>Worth <script>x()</script>following</p>' },
      'sensitive' => false, 'discoverable' => true, 'url' => 'https://remote.example.com/collections/7',
      'topic' => { 'type' => 'Hashtag', 'name' => '#Discovery' }, 'totalItems' => 3, 'orderedItems' => [] }
  end
  let(:collection) { Collection.record!(curator, document) }
  let!(:authorization) do
    FeatureAuthorization.grant!(actor: owner, collection_owner: curator, collection_uri: collection_uri,
                                request_uri: "#{curator.ap_id}/feature_requests/1", collection: collection)
  end

  describe 'GET /api/v1/accounts/:id/in_collections' do
    it 'lists the collections the owner agreed to be featured in, in the shape Mastodon uses' do
      get "/api/v1/accounts/#{owner.id}/in_collections", headers: auth

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body['collections'].size).to eq(1)
      expect(response.parsed_body['collections'].first).to include(
        'id' => collection.id.to_s, 'uri' => collection_uri, 'name' => 'Good people',
        'description' => '<p>Worth following</p>', 'language' => 'en', 'account_id' => curator.id.to_s,
        'local' => false, 'sensitive' => false, 'discoverable' => true,
        'url' => 'https://remote.example.com/collections/7', 'item_count' => 1,
        'tag' => { 'name' => 'Discovery', 'url' => "#{Rails.application.config.activitypub.base_url}/tags/discovery" },
        'items' => [{ 'id' => authorization.id.to_s, 'state' => 'accepted',
                      'created_at' => authorization.created_at.iso8601, 'account_id' => owner.id.to_s }]
      )
    end

    it 'pages with offset' do
      second = Collection.record!(curator, document.merge('id' => "#{collection_uri}0", 'name' => 'More'))
      FeatureAuthorization.grant!(actor: owner, collection_owner: curator, collection_uri: second.uri,
                                  request_uri: "#{curator.ap_id}/feature_requests/2", collection: second)

      get "/api/v1/accounts/#{owner.id}/in_collections", params: { limit: 1 }, headers: auth

      expect(response.parsed_body['collections'].pluck('name')).to eq(['Good people'])
      expect(response.headers['Link']).to include('offset=1').and include('rel="next"')

      get "/api/v1/accounts/#{owner.id}/in_collections", params: { limit: 1, offset: 1 }, headers: auth

      expect(response.parsed_body['collections'].pluck('name')).to eq(['More'])
      expect(response.headers['Link']).not_to include('rel="next"')
    end

    it 'is not shown for another account' do
      get "/api/v1/accounts/#{curator.id}/in_collections", headers: auth

      expect(response).to have_http_status(:forbidden)
    end

    it 'requires signing in' do
      get "/api/v1/accounts/#{owner.id}/in_collections"

      expect(response).to have_http_status(:unauthorized)
    end
  end

  describe 'GET /api/v1/accounts/:id/collections' do
    it 'is empty, because collections cannot be made on letter' do
      get "/api/v1/accounts/#{owner.id}/collections", headers: auth

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq('collections' => [])
    end

    it 'lists the discoverable collections of an account on another server that this server has, newest first' do
      newer = Collection.record!(curator, document.merge('id' => "#{collection_uri}0", 'name' => 'Newer'))
      Collection.record!(curator, document.merge('id' => "#{collection_uri}1", 'name' => 'Hidden', 'discoverable' => false))
      newer.update_columns(created_at: collection.created_at + 1.minute)

      get "/api/v1/accounts/#{curator.id}/collections", headers: auth

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body['collections'].pluck('name')).to eq(['Newer', 'Good people'])
      expect(response.parsed_body['collections'].last)
        .to include('id' => collection.id.to_s, 'account_id' => curator.id.to_s, 'item_count' => 1)
    end

    it 'pages with offset' do
      Collection.record!(curator, document.merge('id' => "#{collection_uri}0", 'name' => 'Newer'))
                .update_columns(created_at: collection.created_at + 1.minute)

      get "/api/v1/accounts/#{curator.id}/collections", params: { limit: 1 }

      expect(response.parsed_body['collections'].pluck('name')).to eq(['Newer'])
      expect(response.headers['Link']).to include('offset=1').and include('rel="next"')

      get "/api/v1/accounts/#{curator.id}/collections", params: { limit: 1, offset: 1 }

      expect(response.parsed_body['collections'].pluck('name')).to eq(['Good people'])
      expect(response.headers['Link']).not_to include('rel="next"')
    end

    it 'is empty when the account blocks the viewer' do
      collection
      create(:block, actor: curator, target_actor: owner)

      get "/api/v1/accounts/#{curator.id}/collections", headers: auth

      expect(response.parsed_body).to eq('collections' => [])
    end

    it 'is not found for an unknown account' do
      get '/api/v1/accounts/0/collections'

      expect(response).to have_http_status(:not_found)
    end

    it 'is not found for a suspended account' do
      curator.update!(suspended: true)

      get "/api/v1/accounts/#{curator.id}/collections"

      expect(response).to have_http_status(:not_found)
    end
  end

  describe 'GET /api/v1/collections/:id' do
    it 'returns the collection with its curator and the featured accounts' do
      get "/api/v1/collections/#{collection.id}", headers: auth

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body['collection']).to include('id' => collection.id.to_s, 'name' => 'Good people')
      expect(response.parsed_body['accounts'].pluck('id')).to eq([curator.id.to_s, owner.id.to_s])
    end

    it 'is not shown while the curator is suspended' do
      curator.update!(suspended: true)

      get "/api/v1/collections/#{collection.id}", headers: auth

      expect(response).to have_http_status(:forbidden)
    end

    it 'is not shown to someone the curator blocks, while it is kept for another account in it' do
      other = create(:actor, username: 'other')
      FeatureAuthorization.grant!(actor: other, collection_owner: curator, collection_uri: collection_uri,
                                  request_uri: "#{curator.ap_id}/feature_requests/2", collection: collection)
      create(:block, actor: curator, target_actor: owner)

      get "/api/v1/collections/#{collection.id}", headers: auth

      expect(response).to have_http_status(:forbidden)
    end

    it 'is not found once the authorization is gone' do
      authorization.destroy!

      get "/api/v1/collections/#{collection.id}", headers: auth

      expect(response).to have_http_status(:not_found)
    end
  end

  describe 'changing collections' do
    let(:message) { 'letter ではコレクションを作れません' }

    it 'refuses to create one with an explanation' do
      post '/api/v1/collections', params: { name: 'Mine' }, headers: auth

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body).to eq('error' => message)
    end

    it 'refuses to edit, delete, or change the items of one' do
      patch "/api/v1/collections/#{collection.id}", params: { name: 'Renamed' }, headers: auth
      expect(response.parsed_body).to eq('error' => message)
      delete "/api/v1/collections/#{collection.id}", headers: auth
      expect(response.parsed_body).to eq('error' => message)
      post "/api/v1/collections/#{collection.id}/items", params: { account_id: curator.id }, headers: auth
      expect(response.parsed_body).to eq('error' => message)
      delete "/api/v1/collections/#{collection.id}/items/#{authorization.id}", headers: auth

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body).to eq('error' => message)
      expect(collection.reload.name).to eq('Good people')
      expect(FeatureAuthorization.count).to eq(1)
    end

    it 'requires the scope to write collections' do
      post '/api/v1/collections', params: { name: 'Mine' }, headers: bearer_headers_for(owner, scopes: 'read')

      expect(response).to have_http_status(:forbidden)
    end
  end

  describe 'GET /api/v2/search' do
    it 'always includes the collections key' do
      get '/api/v2/search', params: { q: 'people' }, headers: auth

      expect(response.parsed_body).to include('collections' => [])

      get '/api/v2/search', params: { q: 'people', type: 'collections' }, headers: auth

      expect(response.parsed_body).to eq('accounts' => [], 'statuses' => [], 'hashtags' => [], 'collections' => [])
    end

    it 'finds a collection this server has by its page or its id when resolving' do
      [collection.url, collection_uri].each do |query|
        get '/api/v2/search', params: { q: query, resolve: 'true', limit: 1 }, headers: auth

        expect(response.parsed_body['collections'].pluck('id')).to eq([collection.id.to_s]), query
        expect(response.parsed_body['accounts']).to be_empty
      end
    end

    it 'does not return the collection of a suspended curator' do
      curator.update!(suspended: true)
      allow(ActivityPubHttpClient).to receive(:fetch_verified).and_return(nil)

      get '/api/v2/search', params: { q: collection.url, resolve: 'true' }, headers: auth

      expect(response.parsed_body['collections']).to be_empty
    end

    it 'does not return the collection of a curator who blocks the searcher' do
      create(:block, actor: curator, target_actor: owner)
      allow(ActivityPubHttpClient).to receive(:fetch_verified).and_return(nil)

      get '/api/v2/search', params: { q: collection.url, resolve: 'true' }, headers: auth

      expect(response.parsed_body['collections']).to be_empty
    end
  end

  describe 'POST /api/v1/collections/:id/items/:item_id/revoke' do
    let(:sent) { [] }

    before do
      sender = instance_double(ActivitySender)
      allow(ActivitySender).to receive(:new).and_return(sender)
      allow(sender).to receive(:send_activity) { |**args| sent << args and { success: true, code: 202 } }
    end

    it 'withdraws the owner from the collection and tells the curator' do
      perform_enqueued_jobs do
        post "/api/v1/collections/#{collection.id}/items/#{authorization.id}/revoke", headers: auth
      end

      expect(response).to have_http_status(:ok)
      expect(FeatureAuthorization.count).to eq(0)
      expect(Collection.count).to eq(0)
      expect(sent.map { |delivery| delivery[:activity]['type'] }).to eq(['Delete'])
      expect(sent.first[:activity]['object']['id']).to eq(authorization.ap_id)

      get "/api/v1/accounts/#{owner.id}/in_collections", headers: auth
      expect(response.parsed_body['collections']).to be_empty
    end

    it 'does not let another account withdraw the owner' do
      someone = create(:actor, username: 'someone')

      post "/api/v1/collections/#{collection.id}/items/#{authorization.id}/revoke", headers: bearer_headers_for(someone)

      expect(response).to have_http_status(:forbidden)
      expect(FeatureAuthorization.count).to eq(1)
    end
  end
end
