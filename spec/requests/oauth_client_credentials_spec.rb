# frozen_string_literal: true

require 'rails_helper'

# /api/v1/apps で登録したアプリ(公開クライアント)でも、client_credentials でアプリのトークンを取れること
# (Mastodonと同じ。doorkeeper は、設定しないと公開クライアントには出さない)
RSpec.describe 'OAuth client credentials', type: :request do
  it 'issues an app token to an app registered through the API' do
    post '/api/v1/apps', params: { client_name: 'Example client', redirect_uris: 'urn:ietf:wg:oauth:2.0:oob',
                                   scopes: 'read write follow push' }
    app = response.parsed_body

    post '/oauth/token', params: { grant_type: 'client_credentials', client_id: app['client_id'],
                                   client_secret: app['client_secret'], scope: 'read' }

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body['access_token']).to be_present
  end
end
