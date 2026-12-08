# frozen_string_literal: true

require 'rails_helper'

# GET /api/v1/accounts/lookup は、Mastodon(ResolveAccountService)と同じく、先頭の @ を許し、
# ユーザ名・ドメインの大文字小文字を区別しない。解釈できないURLは見つからないものとして扱う
RSpec.describe 'Account lookup by acct', type: :request do
  let!(:alice) { create(:actor, username: 'alice') }

  it 'finds a local account written with a leading @' do
    get '/api/v1/accounts/lookup', params: { acct: '@alice' }

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body['id']).to eq(alice.id.to_s)
  end

  it 'finds a known remote account whatever the case of the user name and the domain' do
    bob = create(:actor, :remote, username: 'bob', domain: 'remote.example')

    get '/api/v1/accounts/lookup', params: { acct: '@Bob@Remote.Example' }

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body['id']).to eq(bob.id.to_s)
  end

  it 'finds a local account by its profile page URL and by its id' do
    base_url = Rails.application.config.activitypub.base_url

    ["#{base_url}/@alice", "#{base_url}/users/alice"].each do |url|
      get '/api/v1/accounts/lookup', params: { acct: url }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body['id']).to eq(alice.id.to_s)
    end
  end

  it 'answers not found for a URL it cannot parse' do
    get '/api/v1/accounts/lookup', params: { acct: 'https://bad host.example/users/alice' }

    expect(response).to have_http_status(:not_found)
  end
end
