# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Api::V1::FeaturedTagsController, type: :controller do
  let(:user) { create(:actor, local: true) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Test App', redirect_uri: 'https://localhost', confidential: false)
  end
  let(:access_token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application,
                                    scopes: 'read write', expires_in: 2.hours)
  end

  before { request.headers['Authorization'] = "Bearer #{access_token.token}" }

  describe 'POST #create' do
    it 'features a tag' do
      post :create, params: { name: 'ruby' }

      expect(response).to have_http_status(:ok)
      expect(user.featured_tags.map(&:name)).to eq(['ruby'])
    end

    # Mastodonと同じく、タグの名前にならないもの(数字だけなど)は422にする
    it 'returns 422 for a name that cannot be a tag' do
      post :create, params: { name: '123' }

      expect(response).to have_http_status(:unprocessable_content)
      expect(user.featured_tags).to be_empty
    end
  end
end
