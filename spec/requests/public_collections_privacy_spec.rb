# frozen_string_literal: true

require 'rails_helper'

# ログインなしで誰でも読める文書(フォロー・フォロワーの一覧、outbox、サーバの案内)に出すもの・出さないもの
RSpec.describe 'Public ActivityPub collections and discovery documents', type: :request do
  include ActiveJob::TestHelper

  let!(:owner) { create(:actor, username: 'owner', local: true) }
  let(:base_url) { Rails.application.config.activitypub.base_url }
  let(:activity_json) { { 'Accept' => 'application/activity+json' } }

  describe 'followers and following' do
    let(:follower) { create(:actor, :remote, username: 'mika', domain: 'friend.example', ap_id: 'https://friend.example/users/mika') }
    let(:followed) { create(:actor, :remote, username: 'noa', domain: 'far.example', ap_id: 'https://far.example/users/noa') }

    before do
      perform_enqueued_jobs(only: UpdateFollowerCountsJob) do
        create(:follow, :accepted, actor: follower, target_actor: owner)
        create(:follow, :accepted, actor: owner, target_actor: followed)
      end
    end

    it 'gives the number of followers without naming them' do
      get '/users/owner/followers', headers: activity_json

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq('application/activity+json')
      expect(ActiveSupport::JSON.decode(response.body))
        .to include('id' => "#{base_url}/users/owner/followers", 'type' => 'OrderedCollection', 'totalItems' => 1)
      expect(response.body).not_to include('friend.example')
    end

    it 'gives the number of followed accounts without naming them' do
      get '/users/owner/following', headers: activity_json

      expect(response).to have_http_status(:ok)
      expect(ActiveSupport::JSON.decode(response.body)).to include('id' => "#{base_url}/users/owner/following", 'totalItems' => 1)
      expect(response.body).not_to include('far.example')
    end

    it 'answers 404 for an account of another server or an unknown name' do
      get "/users/#{follower.username}/followers", headers: activity_json
      expect(response).to have_http_status(:not_found)

      get '/users/nobody/following', headers: activity_json
      expect(response).to have_http_status(:not_found)
    end
  end

  describe 'outbox' do
    it 'lists the public and unlisted posts, and neither followers-only posts nor direct messages' do
      create(:activity_pub_object, actor: owner, content: 'Open to everyone')
      create(:activity_pub_object, :unlisted, actor: owner, content: 'Quietly public')
      create(:activity_pub_object, :private, actor: owner, content: 'For my followers')
      create(:activity_pub_object, :direct, actor: owner, content: 'For one person')

      get '/users/owner/outbox', params: { page: 'true' }, headers: activity_json

      expect(response).to have_http_status(:ok)
      expect(response.body).to include('Open to everyone', 'Quietly public')
      expect(response.body).not_to include('For my followers')
      expect(response.body).not_to include('For one person')
    end
  end

  describe 'discovery' do
    it 'points WebFinger clients to the lookup URL in host-meta' do
      get '/.well-known/host-meta'

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq('application/xrd+xml')
      link = Nokogiri::XML(response.body).remove_namespaces!.at_xpath('//Link[@rel="lrdd"]')
      expect(link['template']).to eq("#{base_url}/.well-known/webfinger?resource={uri}")
    end

    it 'points to a NodeInfo document that this server serves' do
      get '/.well-known/nodeinfo'

      expect(response).to have_http_status(:ok)
      href = response.parsed_body['links'].sole['href']
      expect(href).to start_with("#{base_url}/nodeinfo/")

      get URI(href).path
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include('software', 'protocols' => ['activitypub'])
    end
  end
end
