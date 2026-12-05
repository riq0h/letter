# frozen_string_literal: true

require 'rails_helper'

# スクリプトを実行できるスキームのredirect_uriを持つアプリを登録させない(Mastodonと同じ)
RSpec.describe 'POST /api/v1/apps redirect_uris' do # rubocop:disable RSpec/DescribeClass
  def register(uri)
    post '/api/v1/apps', params: { client_name: 'Client', redirect_uris: uri, scopes: 'read' }
  end

  it 'rejects a javascript: redirect_uri' do
    register('javascript://app.example/%0Aalert(1)')

    expect(response).to have_http_status(:unprocessable_content)
    expect(Doorkeeper::Application.count).to eq(0)
  end

  it 'rejects data: and vbscript: redirect_uris' do
    ['data://app.example/x', 'VBScript://app.example/x'].each do |uri|
      register(uri)

      expect(response).to have_http_status(:unprocessable_content)
    end
  end

  it 'accepts https and app-specific schemes' do
    ['https://app.example/callback', 'org.example.app://callback'].each do |uri|
      register(uri)

      expect(response).to have_http_status(:created)
    end
  end
end
