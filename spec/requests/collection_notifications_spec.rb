# frozen_string_literal: true

require 'rails_helper'

# 他サーバの人のコレクションに載ったこと(added_to_collection)と、載っているコレクションが編集されたこと
# (collection_update)の通知(Mastodon 4.6)。通知にはコレクションを載せ、その種類を知らないと言ったクライアントには
# 代わりの文(fallback)も載せる。同意が無くなったら、保存したコレクションと通知を消す
RSpec.describe 'Notifications about collections', type: :request do
  include ActiveJob::TestHelper

  let(:owner) { create(:actor, username: 'owner', discoverable: true, manually_approves_followers: false) }
  let(:curator) { create(:actor, :remote, username: 'curator') }
  let(:collection_uri) { 'https://remote.example.com/ap/users/1/collections/7' }
  let(:item_uri) { 'https://remote.example.com/ap/users/1/collection_items/42' }
  let(:auth) { bearer_headers_for(owner) }
  let(:document) do
    { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => collection_uri, 'type' => 'FeaturedCollection',
      'attributedTo' => curator.ap_id, 'name' => 'Good people', 'summary' => '<p>Worth following</p>',
      'sensitive' => false, 'discoverable' => true, 'url' => 'https://remote.example.com/collections/7',
      'totalItems' => 1, 'orderedItems' => [] }
  end
  let(:verifier) { instance_double(HttpSignatureVerifier, verify!: true) }
  let(:inbox_headers) do
    { 'Content-Type' => 'application/activity+json',
      'Signature' => %(keyId="#{curator.ap_id}#main-key",algorithm="rsa-sha256",headers="(request-target) host date",signature="x") }
  end

  def accept_request
    request = { 'id' => "#{curator.ap_id}/feature_requests/1", 'object' => owner.ap_id, 'instrument' => collection_uri }
    ProcessFeatureRequestJob.perform_now(request, curator.id)
  end

  def deliver(type, object, extra = {})
    activity = { '@context' => 'https://www.w3.org/ns/activitystreams', 'type' => type, 'actor' => curator.ap_id,
                 'object' => object }.merge(extra)
    post '/inbox', params: activity.to_json, headers: inbox_headers
  end

  def notifications(params = {})
    get '/api/v1/notifications', params: params, headers: auth
    response.parsed_body
  end

  before do
    allow(HttpSignatureVerifier).to receive(:new).and_return(verifier)
    sender = instance_double(ActivitySender)
    allow(ActivitySender).to receive(:new).and_return(sender)
    allow(sender).to receive(:send_activity).and_return(success: true, code: 202)
    allow(ActivityPubHttpClient).to receive(:fetch_verified!).with(collection_uri, signing_actor: owner).and_return(document)
    accept_request
  end

  describe 'being added to a collection' do
    it 'carries the collection' do
      notification = notifications.first

      expect(notification).to include('type' => 'added_to_collection')
      expect(notification['account']['id']).to eq(curator.id.to_s)
      expect(notification['collection']).to include('id' => Collection.last.id.to_s, 'name' => 'Good people',
                                                    'account_id' => curator.id.to_s, 'item_count' => 1)
      expect(notification).not_to have_key('fallback')
    end

    it 'carries a fallback for a client that says it does not know the type' do
      notification = notifications(supported_types: %w[mention follow]).first

      expect(notification['fallback']['title']).to include('curator').and include(curator.ap_id)
      expect(notification['fallback']['summary']).to include('https://remote.example.com/collections/7')
      expect(notification['fallback']).to have_key('description')
    end

    it 'carries no fallback for a client that knows the type' do
      expect(notifications(supported_types: %w[mention added_to_collection]).first).not_to have_key('fallback')
    end

    it 'is a group with the collection in grouped notifications' do
      get '/api/v2/notifications', params: { supported_types: %w[mention] }, headers: auth

      group = response.parsed_body['notification_groups'].first
      expect(group).to include('type' => 'added_to_collection', 'sample_account_ids' => [curator.id.to_s])
      expect(group['collection']['name']).to eq('Good people')
      expect(group['fallback']['title']).to include('curator')
    end

    it 'still carries a fallback on the next page reached through the Link header' do
      create(:notification, :follow_notification, account: owner)

      %w[/api/v1/notifications /api/v2/notifications].each do |path|
        get path, params: { supported_types: %w[mention], limit: 1 }, headers: auth
        next_url = response.headers['Link'][/<([^>]+)>; rel="next"/, 1]

        get next_url, headers: auth

        body = response.parsed_body
        entry = path.end_with?('v2/notifications') ? body['notification_groups'].first : body.first
        expect(entry).to include('type' => 'added_to_collection')
        expect(entry['fallback']['title']).to include('curator')
      end
    end
  end

  describe 'an edit of the collection' do
    it 'updates the collection and tells the owner, replacing an earlier notice of an edit' do
      deliver('Update', document.merge('name' => 'Great people'))
      deliver('Update', document.merge('name' => 'The best people'))

      expect(response).to have_http_status(:accepted)
      expect(Collection.last.name).to eq('The best people')
      updates = notifications.select { |notification| notification['type'] == 'collection_update' }
      expect(updates.size).to eq(1)
      expect(updates.first['collection']['name']).to eq('The best people')
    end

    it 'does not tell the owner when nothing they would see changed' do
      deliver('Update', document.merge('totalItems' => 2))

      expect(notifications.pluck('type')).to eq(['added_to_collection'])
    end

    it 'is ignored when it comes from someone other than the curator' do
      deliver('Update', document.merge('name' => 'Hijacked', 'attributedTo' => 'https://remote.example.com/users/other'))

      expect(Collection.last.name).to eq('Good people')
    end

    it 'is ignored when another account on the same server claims the collection as its own' do
      other = create(:actor, :remote, username: 'other')
      activity = { '@context' => 'https://www.w3.org/ns/activitystreams', 'type' => 'Update', 'actor' => other.ap_id,
                   'object' => document.merge('name' => 'Hijacked', 'attributedTo' => other.ap_id) }
      headers = inbox_headers.merge('Signature' => inbox_headers['Signature'].sub(curator.ap_id, other.ap_id))

      post '/inbox', params: activity.to_json, headers: headers

      expect(response).to have_http_status(:accepted)
      expect(Collection.last.name).to eq('Good people')
      expect(notifications.pluck('type')).to eq(['added_to_collection'])
    end
  end

  describe 'the end of the authorization' do
    def in_collections
      get "/api/v1/accounts/#{owner.id}/in_collections", headers: auth
      response.parsed_body['collections']
    end

    it 'forgets the collection and its notifications when the curator removes the owner' do
      deliver('Update', document.merge('name' => 'Great people'))
      deliver('Add', { 'id' => item_uri, 'type' => 'FeaturedItem', 'featuredObject' => owner.ap_id }, 'target' => collection_uri)
      deliver('Remove', item_uri, 'target' => collection_uri)

      expect(Collection.count).to eq(0)
      expect(in_collections).to be_empty
      expect(notifications).to be_empty
    end

    it 'forgets the collection when the owner blocks the curator' do
      create(:block, actor: owner, target_actor: curator)

      expect(Collection.count).to eq(0)
      expect(in_collections).to be_empty
    end

    it 'keeps the collection while another account on this server is still in it' do
      other = create(:actor, username: 'other')
      FeatureAuthorization.grant!(actor: other, collection_owner: curator, collection_uri: collection_uri,
                                  request_uri: "#{curator.ap_id}/feature_requests/2", collection: Collection.last)

      create(:block, actor: owner, target_actor: curator)

      expect(Collection.count).to eq(1)
      expect(in_collections).to be_empty
    end
  end
end
