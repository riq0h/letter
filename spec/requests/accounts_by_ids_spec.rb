# frozen_string_literal: true

require 'rails_helper'

# 複数のアカウントをまとめて取る GET /api/v1/accounts?id[]=(Mastodon 4.3)。コレクションのカードで、作り手と
# 載っている人の名前と顔写真を出すのにクライアントが使う
RSpec.describe 'GET /api/v1/accounts', type: :request do
  let(:curator) { create(:actor, :remote, display_name: 'Curator') }
  let(:member) { create(:actor, username: 'member', local: true) }
  let(:suspended) { create(:actor, :remote, suspended: true) }

  it 'returns the requested accounts once each, leaving out unknown and suspended ones' do
    get '/api/v1/accounts', params: { id: [curator.id, member.id, curator.id, suspended.id, 0] }

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.pluck('id')).to contain_exactly(curator.id.to_s, member.id.to_s)
    expect(response.parsed_body.find { |account| account['id'] == curator.id.to_s })
      .to include('display_name' => 'Curator', 'username' => curator.username)
  end

  it 'answers with an empty list, not an error, when the ids are not plain values' do
    ["id[a]=#{curator.id}", "id[][]=#{curator.id}"].each do |query|
      get "/api/v1/accounts?#{query}"

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq([])
    end
  end

  it 'refuses too many ids at once' do
    get '/api/v1/accounts', params: { id: (1..81).to_a }

    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body['error']).to be_present
  end
end
