# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Api::V1::StatusesController, type: :controller do
  let(:user) { create(:actor, local: true) }
  let(:application) do
    Doorkeeper::Application.create!(
      name: 'Test App',
      redirect_uri: 'https://localhost',
      confidential: false
    )
  end
  let(:access_token) do
    Doorkeeper::AccessToken.create!(
      resource_owner_id: user.id,
      application: application,
      scopes: 'read write',
      expires_in: 2.hours
    )
  end

  before do
    request.headers['Authorization'] = "Bearer #{access_token.token}"
  end

  describe 'POST #mute' do
    it 'returns status with muted true' do
      status = create(:activity_pub_object, :note, actor: user)

      post :mute, params: { id: status.id }

      expect(response).to have_http_status(:ok)
      json = response.parsed_body
      expect(json['id']).to eq(status.id.to_s)
      expect(json['muted']).to be(true)
    end

    it 'saves the mute of the conversation, so that the status stays muted' do
      status = create(:activity_pub_object, :note, actor: user)

      post :mute, params: { id: status.id }
      get :show, params: { id: status.id }

      expect(response.parsed_body['muted']).to be(true)
      expect(user.conversation_mutes.pluck(:conversation_ap_id)).to eq([status.conversation_ap_id])
    end

    it 'marks the other statuses of the conversation as muted' do
      status = create(:activity_pub_object, :note, actor: user)
      reply = create(:activity_pub_object, :note, actor: create(:actor, :remote), in_reply_to_ap_id: status.ap_id)
      unrelated = create(:activity_pub_object, :note, actor: user)

      post :mute, params: { id: reply.id }

      get :show, params: { id: status.id }
      expect(response.parsed_body['muted']).to be(true)
      get :show, params: { id: unrelated.id }
      expect(response.parsed_body['muted']).to be(false)
    end

    it 'does not fail when the conversation is already muted' do
      status = create(:activity_pub_object, :note, actor: user)

      2.times { post :mute, params: { id: status.id } }

      expect(response).to have_http_status(:ok)
      expect(user.conversation_mutes.count).to eq(1)
    end

    it 'requires authentication' do
      status = create(:activity_pub_object, :note, actor: user)
      request.headers['Authorization'] = nil

      post :mute, params: { id: status.id }

      expect(response).to have_http_status(:unauthorized)
    end
  end

  describe 'POST #unmute' do
    it 'returns status with muted false' do
      status = create(:activity_pub_object, :note, actor: user)

      post :unmute, params: { id: status.id }

      expect(response).to have_http_status(:ok)
      json = response.parsed_body
      expect(json['id']).to eq(status.id.to_s)
      expect(json['muted']).to be(false)
    end

    it 'removes the mute of the conversation' do
      status = create(:activity_pub_object, :note, actor: user)
      user.mute_conversation!(status)

      post :unmute, params: { id: status.id }

      expect(response.parsed_body['muted']).to be(false)
      expect(user.conversation_mutes.count).to eq(0)
      get :show, params: { id: status.id }
      expect(response.parsed_body['muted']).to be(false)
    end

    it 'requires authentication' do
      status = create(:activity_pub_object, :note, actor: user)
      request.headers['Authorization'] = nil

      post :unmute, params: { id: status.id }

      expect(response).to have_http_status(:unauthorized)
    end
  end
end
