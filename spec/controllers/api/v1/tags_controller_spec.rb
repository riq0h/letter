# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Api::V1::TagsController, type: :controller do
  let(:user) { create(:actor, local: true) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Test App', redirect_uri: 'https://localhost', confidential: false)
  end
  let(:access_token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application,
                                    scopes: 'read write write:follows', expires_in: 2.hours)
  end

  before { request.headers['Authorization'] = "Bearer #{access_token.token}" }

  describe 'POST #follow' do
    it 'follows a tag, creating it if needed' do
      post :follow, params: { id: 'Ruby' }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body['following']).to be(true)
      expect(user.followed_tags.map(&:name)).to eq(['ruby'])
    end

    # Mastodonと同じく、タグの名前にならないもの(数字だけなど)は404にする
    it 'returns 404 for a name that cannot be a tag' do
      post :follow, params: { id: '123' }

      expect(response).to have_http_status(:not_found)
      expect(Tag.where(name: '123')).to be_empty
      expect(user.followed_tags).to be_empty
    end

    it 'still follows a tag stored under the earlier rule' do
      Tag.new(name: '39').save!(validate: false)

      post :follow, params: { id: '39' }

      expect(response).to have_http_status(:ok)
      expect(user.followed_tags.map(&:name)).to eq(['39'])
    end
  end
end
