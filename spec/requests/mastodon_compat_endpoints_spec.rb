# frozen_string_literal: true

require 'rails_helper'

# Mastodonにあって letter に無かったエンドポイント。ほかのアクションに入って404にならず、Mastodonと同じ形で答える
RSpec.describe 'Endpoints added for Mastodon clients', type: :request do
  let(:user) { create(:actor, username: 'owner', local: true) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback', confidential: false)
  end
  let(:token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application, scopes: 'read write follow',
                                    expires_in: 2.hours)
  end
  let(:auth) { { 'Authorization' => "Bearer #{token.token}" } }

  describe 'GET /api/v1/notifications/unread_count' do
    it 'counts the notifications after the read position' do
      read = create(:notification, :follow_notification, account: user)
      create(:notification, :follow_notification, account: user)
      create(:notification, :follow_notification, account: user)
      Marker.create!(actor: user, timeline: 'notifications', last_read_id: read.id.to_s)

      get '/api/v1/notifications/unread_count', headers: auth

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq('count' => 2)
    end
  end

  describe '/api/v1/notifications/policy and /api/v2/notifications/policy' do
    it 'accepts an update and answers with the current settings' do
      patch '/api/v1/notifications/policy', params: { filter_not_following: true }, headers: auth
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include('filter_not_following' => false)

      put '/api/v2/notifications/policy', params: { for_not_following: 'drop' }, headers: auth
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include('for_not_following' => 'accept')
    end
  end

  describe '/api/v1/notifications/requests' do
    it 'has no requests' do
      get '/api/v1/notifications/requests', headers: auth
      expect(response.parsed_body).to eq([])

      get '/api/v1/notifications/requests/merged', headers: auth
      expect(response.parsed_body).to eq('merged' => true)

      get '/api/v1/notifications/requests/1', headers: auth
      expect(response).to have_http_status(:not_found)

      post '/api/v1/notifications/requests/dismiss', params: { id: ['1'] }, headers: auth
      expect(response.parsed_body).to eq({})
    end
  end

  describe 'GET /api/v1/accounts/familiar_followers' do
    it 'lists the accounts the user follows that follow each account, the user included' do
      friend = create(:actor, :remote)
      stranger = create(:actor, :remote)
      other = create(:actor, username: 'other', local: true)
      create(:follow, :accepted, actor: user, target_actor: friend)
      create(:follow, :accepted, actor: friend, target_actor: user)
      create(:follow, :accepted, actor: friend, target_actor: other)
      create(:follow, :accepted, actor: stranger, target_actor: other)

      get '/api/v1/accounts/familiar_followers', params: { id: [other.id, user.id, stranger.id] }, headers: auth

      expect(response).to have_http_status(:ok)
      result = response.parsed_body.to_h { |entry| [entry['id'], entry['accounts'].pluck('id')] }
      expect(result).to eq(other.id.to_s => [friend.id.to_s], user.id.to_s => [friend.id.to_s], stranger.id.to_s => [])
    end
  end

  describe 'endorsements' do
    let(:account) { create(:actor, :remote) }

    it 'lists no endorsed accounts and accepts unendorse over POST' do
      get "/api/v1/accounts/#{account.id}/endorsements"
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq([])

      %w[unpin unendorse].each do |action|
        post "/api/v1/accounts/#{account.id}/#{action}", headers: auth

        expect(response).to have_http_status(:ok), action
        expect(response.parsed_body).to include('id' => account.id.to_s, 'endorsed' => false)
      end
    end
  end

  describe 'POST /api/v1/conversations/:id/unread' do
    it 'marks the conversation unread' do
      partner = create(:actor, :remote)
      message = create(:activity_pub_object, :remote, :direct, actor: partner)
      conversation = Conversation.create!(last_status: message, unread: false)
      [user, partner].each { |actor| conversation.conversation_participants.create!(actor: actor) }

      post "/api/v1/conversations/#{conversation.id}/unread", headers: auth

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body['unread']).to be(true)
      expect(conversation.reload.unread).to be(true)
    end
  end

  describe 'GET /api/v1/statuses' do
    let(:author) { create(:actor, :remote) }

    it 'returns the visible statuses in the order asked' do
      first = create(:activity_pub_object, :remote, actor: author)
      second = create(:activity_pub_object, :remote, actor: author)
      hidden = create(:activity_pub_object, :remote, :private, actor: author)

      get '/api/v1/statuses', params: { id: [second.id, 'missing', hidden.id, first.id] }, headers: auth

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.pluck('id')).to eq([second.id, first.id])
    end

    it 'refuses too many ids' do
      get '/api/v1/statuses', params: { id: (1..41).map(&:to_s) }, headers: auth

      expect(response).to have_http_status(:unprocessable_content)
    end
  end

  describe 'DELETE /api/v1/media/:id' do
    it 'deletes media that is not attached to a status' do
      media = create(:media_attachment, actor: user, object: nil)

      delete "/api/v1/media/#{media.id}", headers: auth

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq({})
      expect(MediaAttachment.exists?(media.id)).to be(false)
    end

    it 'refuses media of a status' do
      status = create(:activity_pub_object, actor: user)
      media = create(:media_attachment, actor: user, object: status)

      delete "/api/v1/media/#{media.id}", headers: auth

      expect(response).to have_http_status(:unprocessable_content)
      expect(MediaAttachment.exists?(media.id)).to be(true)
    end
  end

  describe 'keywords and statuses of a v2 filter' do
    let(:filter) { Filter.create!(actor: user, title: 'Spoilers', context: %w[home], filter_action: 'warn') }

    it 'adds, changes and removes a keyword' do
      post "/api/v2/filters/#{filter.id}/keywords", params: { keyword: 'finale', whole_word: 'true' }, headers: auth
      expect(response).to have_http_status(:ok)
      keyword_id = response.parsed_body['id']
      expect(response.parsed_body).to include('keyword' => 'finale', 'whole_word' => true)

      put "/api/v2/filters/keywords/#{keyword_id}", params: { keyword: 'ending' }, headers: auth
      expect(response.parsed_body).to include('id' => keyword_id, 'keyword' => 'ending')

      get "/api/v2/filters/#{filter.id}/keywords", headers: auth
      expect(response.parsed_body.pluck('keyword')).to eq(['ending'])

      delete "/api/v2/filters/keywords/#{keyword_id}", headers: auth
      expect(response.parsed_body).to eq({})
      expect(filter.filter_keywords.reload).to be_empty
    end

    it 'adds and removes a status' do
      status = create(:activity_pub_object, :remote, actor: create(:actor, :remote))

      post "/api/v2/filters/#{filter.id}/statuses", params: { status_id: status.id }, headers: auth
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include('status_id' => status.id)

      get "/api/v2/filters/statuses/#{response.parsed_body['id']}", headers: auth
      expect(response.parsed_body).to include('status_id' => status.id)

      delete "/api/v2/filters/statuses/#{response.parsed_body['id']}", headers: auth
      expect(filter.filter_statuses.reload).to be_empty
    end

    it 'does not touch the keywords of another account' do
      other_filter = Filter.create!(actor: create(:actor, local: true), title: 'Other', context: %w[home], filter_action: 'warn')
      keyword = other_filter.filter_keywords.create!(keyword: 'secret', whole_word: false)

      delete "/api/v2/filters/keywords/#{keyword.id}", headers: auth

      expect(response).to have_http_status(:not_found)
      expect(keyword.reload).to be_persisted
    end
  end
end
