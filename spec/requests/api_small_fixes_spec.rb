# frozen_string_literal: true

require 'rails_helper'

# 会話の削除・ドメインブロックの解除・メディアの更新・設定の取得の、APIの細かな動き
RSpec.describe 'Small API behaviours', type: :request do
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback', confidential: false)
  end
  let(:token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: owner.id, application: application, scopes: 'read write follow',
                                    expires_in: 2.hours)
  end
  let(:headers) { { 'Authorization' => "Bearer #{token.token}" } }

  describe 'DELETE /api/v1/conversations/:id' do
    it 'removes the conversation and keeps its messages' do
      partner = create(:actor, :remote)
      conversation = Conversation.find_or_create_for_actors([owner, partner])
      message = create(:activity_pub_object, :remote, actor: partner, visibility: 'direct', conversation: conversation)
      conversation.update_last_status!(message)

      delete "/api/v1/conversations/#{conversation.id}", headers: headers

      expect(response).to have_http_status(:ok)
      expect(Conversation.exists?(conversation.id)).to be(false)
      expect(message.reload.conversation_id).to be_nil
    end
  end

  describe 'domain blocks' do
    it 'answers an unblock of a domain that is not blocked with an empty success' do
      delete '/api/v1/domain_blocks', params: { domain: 'never-blocked.example' }, headers: headers

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq({})
    end

    it 'stores an internationalized domain in the form account domains are recorded in' do
      post '/api/v1/domain_blocks', params: { domain: 'Bücher.example' }, headers: headers

      expect(response).to have_http_status(:created)
      expect(owner.domain_blocks.pluck(:domain)).to eq(['xn--bcher-kva.example'])

      delete '/api/v1/domain_blocks', params: { domain: 'bücher.example' }, headers: headers

      expect(owner.domain_blocks.count).to eq(0)
    end
  end

  describe '/api/v1/media/:id' do
    it 'does not change the description of media that is already on a post' do
      status = create(:activity_pub_object, :note, actor: owner)
      media = create(:media_attachment, actor: owner, object: status, description: 'Posted text')

      put "/api/v1/media/#{media.id}", params: { description: 'Changed only here' }, headers: headers

      expect(response).to have_http_status(:not_found)
      expect(media.reload.description).to eq('Posted text')
    end

    it 'still changes the description of media that is not on a post yet' do
      media = create(:media_attachment, actor: owner, description: 'Draft')

      put "/api/v1/media/#{media.id}", params: { description: 'Better text' }, headers: headers

      expect(response).to have_http_status(:ok)
      expect(media.reload.description).to eq('Better text')
    end

    it 'refuses a token that belongs to no user instead of failing' do
      app_token = Doorkeeper::AccessToken.create!(application: application, scopes: 'write', expires_in: 2.hours)
      media = create(:media_attachment, actor: owner)

      get "/api/v1/media/#{media.id}", headers: { 'Authorization' => "Bearer #{app_token.token}" }

      expect(response.status).to be_between(400, 499)
    end
  end

  describe 'GET /api/v1/preferences' do
    it 'reports a setting that is turned off as off in the old key as well' do
      owner.update!(settings: { 'reading:autoplay:gifs' => false })

      get '/api/v1/preferences', headers: headers

      expect(response.parsed_body).to include('reading:autoplay:gifs' => false, 'auto_play_gif' => false)
    end
  end
end
