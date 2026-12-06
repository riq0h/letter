# frozen_string_literal: true

require 'rails_helper'

# アプリのトークン(client_credentials。利用者がいない)では、フォローもフォローの解除もできない
RSpec.describe 'Following with a token that has no user', type: :request do
  let(:target) { create(:actor, :remote) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'urn:ietf:wg:oauth:2.0:oob', confidential: false)
  end
  let(:app_token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: nil, application: application, scopes: 'read write follow')
  end
  let(:headers) { { 'Authorization' => "Bearer #{app_token.token}" } }

  before { create(:actor) }

  it 'refuses to follow' do
    expect do
      post "/api/v1/accounts/#{target.id}/follow", headers: headers
    end.not_to change(Follow, :count)

    expect(response).to have_http_status(:unauthorized)
  end

  it 'refuses to unfollow' do
    post "/api/v1/accounts/#{target.id}/unfollow", headers: headers

    expect(response).to have_http_status(:unauthorized)
  end
end
