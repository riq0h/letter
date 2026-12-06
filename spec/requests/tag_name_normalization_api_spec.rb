# frozen_string_literal: true

require 'rails_helper'

# APIに送られたタグの名前は、投稿のタグと同じ規則でそろえる(全角・半角、大文字・小文字、先頭の#)
RSpec.describe 'Tag names sent to the API', type: :request do
  let!(:user) { create(:actor, local: true) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Test App', redirect_uri: 'https://localhost', confidential: false)
  end
  let(:access_token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application,
                                    scopes: 'read write follow', expires_in: 2.hours)
  end
  let(:auth) { { 'Authorization' => "Bearer #{access_token.token}" } }

  describe 'POST /api/v1/featured_tags' do
    it 'features the existing tag for a full-width name' do
      tag = Tag.find_or_create_by_display_name('ruby')

      post '/api/v1/featured_tags', params: { name: 'Ｒｕｂｙ' }, headers: auth

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body['name']).to eq('ruby')
      expect(user.featured_tags.pluck(:tag_id)).to eq([tag.id])
    end

    it 'accepts a name written with the hash sign' do
      post '/api/v1/featured_tags', params: { name: '#Photo' }, headers: auth

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body['name']).to eq('Photo')
      expect(user.featured_tags.joins(:tag).pluck('tags.name')).to eq(['photo'])
    end

    it 'refuses a name that cannot be a tag' do
      post '/api/v1/featured_tags', params: { name: '123' }, headers: auth

      expect(response).to have_http_status(:unprocessable_content)
      expect(user.featured_tags).to be_empty
    end
  end

  describe 'POST /api/v1/tags/:id/follow' do
    it 'follows the tag whose name the given name normalizes to' do
      tag = Tag.find_or_create_by_display_name('ruby')

      post "/api/v1/tags/#{CGI.escape('Ｒｕｂｙ')}/follow", headers: auth

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include('name' => 'ruby', 'following' => true)
      expect(user.followed_tags.pluck(:tag_id)).to eq([tag.id])
    end
  end
end
