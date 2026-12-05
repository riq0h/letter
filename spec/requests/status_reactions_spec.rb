# frozen_string_literal: true

require 'rails_helper'

# お気に入り・ブーストのやり直しと取り消し、応答の件数(Mastodonと同じ)
RSpec.describe 'Favouriting and boosting', type: :request do
  let(:user) { create(:actor) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Test App', redirect_uri: 'https://localhost', confidential: false)
  end
  let(:access_token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application,
                                    scopes: 'read write', expires_in: 2.hours)
  end
  let(:auth) { { 'Authorization' => "Bearer #{access_token.token}" } }
  let(:author) { create(:actor, :remote) }
  let(:status) { create(:activity_pub_object, :note, actor: author, visibility: 'public') }

  def activities(type)
    Activity.where(activity_type: type, actor: user, target_ap_id: status.ap_id)
  end

  describe 'favourite' do
    it 'sends one Like even when the client favourites twice' do
      post "/api/v1/statuses/#{status.id}/favourite", headers: auth
      post "/api/v1/statuses/#{status.id}/favourite", headers: auth

      expect(response).to have_http_status(:ok)
      expect(activities('Like').count).to eq(1)
    end

    it 'answers with the count after favouriting and after undoing it' do
      post "/api/v1/statuses/#{status.id}/favourite", headers: auth
      expect(response.parsed_body).to include('favourited' => true, 'favourites_count' => 1)

      post "/api/v1/statuses/#{status.id}/unfavourite", headers: auth
      expect(response.parsed_body).to include('favourited' => false, 'favourites_count' => 0)
    end

    it 'can be undone when no Like was recorded, without sending an Undo' do
      Favourite.create!(actor: user, object: status)

      post "/api/v1/statuses/#{status.id}/unfavourite", headers: auth

      expect(response).to have_http_status(:ok)
      expect(user.favourites.exists?(object: status)).to be(false)
      expect(activities('Undo')).to be_empty
    end
  end

  describe 'reblog' do
    it 'sends one Announce even when the client boosts twice' do
      post "/api/v1/statuses/#{status.id}/reblog", headers: auth
      post "/api/v1/statuses/#{status.id}/reblog", headers: auth

      expect(response).to have_http_status(:ok)
      expect(activities('Announce').count).to eq(1)
    end

    it 'answers with the boost itself, holding the boosted post with the new count' do
      post "/api/v1/statuses/#{status.id}/reblog", headers: auth

      boost = user.reblogs.find_by(object: status)
      expect(response.parsed_body['id']).to eq(boost.timeline_id)
      expect(response.parsed_body['account']['id']).to eq(user.id.to_s)
      expect(response.parsed_body['reblog']).to include('id' => status.id.to_s, 'reblogged' => true, 'reblogs_count' => 1)
    end

    it 'can be undone when no Announce was recorded, and answers with the new count' do
      Reblog.create!(actor: user, object: status)

      post "/api/v1/statuses/#{status.id}/unreblog", headers: auth

      expect(response).to have_http_status(:ok)
      expect(user.reblogs.exists?(object: status)).to be(false)
      expect(response.parsed_body).to include('reblogged' => false, 'reblogs_count' => 0)
    end
  end
end
