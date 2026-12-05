# frozen_string_literal: true

require 'rails_helper'

# 「_」を含む語の部分一致検索。SQLiteのLIKEはESCAPEを付けないと、エスケープの「\」を普通の文字として扱う
RSpec.describe 'Searching words with an underscore', type: :request do
  let(:user) { create(:actor, username: 'owner') }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Test App', redirect_uri: 'https://localhost', confidential: false)
  end
  let(:access_token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application,
                                    scopes: 'read', expires_in: 2.hours)
  end
  let(:auth) { { 'Authorization' => "Bearer #{access_token.token}" } }

  it 'finds a hashtag with an underscore' do
    Tag.create!(name: 'star_rail')
    Tag.create!(name: 'starxrail')

    get '/api/v2/search', params: { q: '#star_rail', type: 'hashtags' }, headers: auth

    expect(response.parsed_body['hashtags'].pluck('name')).to eq(['star_rail'])
  end

  it 'finds a local account with an underscore in its name' do
    create(:actor, username: 'rin_k', display_name: 'Rin')
    create(:actor, username: 'rinxk', display_name: 'Other')

    get '/api/v1/accounts/search', params: { q: 'rin_k' }, headers: auth

    expect(response.parsed_body.pluck('username')).to eq(['rin_k'])
  end
end
