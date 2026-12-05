# frozen_string_literal: true

require 'rails_helper'

# アプリの登録で受け付けるスコープとredirect_uriは、Mastodonと同じ
RSpec.describe 'POST /api/v1/apps' do # rubocop:disable RSpec/DescribeClass
  def register(**params)
    post '/api/v1/apps', params: { client_name: 'Client', redirect_uris: 'https://app.example/callback', **params }
  end

  it 'accepts the scopes Mastodon knows' do
    register(scopes: 'profile read write:conversations admin:read:accounts admin:write:reports')

    expect(response).to have_http_status(:created)
    expect(Doorkeeper::Application.last.scopes.to_a).to include('profile', 'write:conversations', 'admin:read:accounts')
  end

  it 'refuses a scope this server does not know' do
    register(scopes: 'read everything')

    expect(response).to have_http_status(:unprocessable_content)
    expect(Doorkeeper::Application.count).to eq(0)
  end

  it 'accepts a loopback redirect_uri over http' do
    register(redirect_uris: 'http://127.0.0.1:8080/callback', scopes: 'read')

    expect(response).to have_http_status(:created)
  end
end
