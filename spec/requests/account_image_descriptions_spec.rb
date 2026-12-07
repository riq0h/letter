# frozen_string_literal: true

require 'rails_helper'

# Accountの avatar_description・header_description(アバター・ヘッダーの代替テキスト)。
# クライアントはこれを画像の alt に使う(MastodonのREST::AccountSerializerと同じ)
RSpec.describe 'Image descriptions of an account', type: :request do
  let(:user) { create(:actor) }
  let(:auth) { bearer_headers_for(user) }
  let(:other) do
    create(:actor, :remote, domain: 'origin.example', avatar_description: 'A cup of tea', header_description: 'A tea field')
  end

  it 'returns the descriptions of another account' do
    get "/api/v1/accounts/#{other.id}", headers: auth

    expect(response.parsed_body).to include('avatar_description' => 'A cup of tea', 'header_description' => 'A tea field')
  end

  it 'returns empty text when there is no description' do
    get "/api/v1/accounts/#{create(:actor, :remote, domain: 'plain.example').id}", headers: auth

    expect(response.parsed_body).to include('avatar_description' => '', 'header_description' => '')
  end

  it 'returns empty text for a suspended account' do
    other.update!(suspended: true)

    get "/api/v1/accounts/#{other.id}", headers: auth

    expect(response.parsed_body).to include('avatar_description' => '', 'header_description' => '')
  end

  it 'returns the descriptions with the account of a status' do
    create(:activity_pub_object, :remote, actor: other, visibility: 'public')

    get "/api/v1/accounts/#{other.id}/statuses", headers: auth

    expect(response.parsed_body.first['account']).to include('avatar_description' => 'A cup of tea')
  end

  it 'returns the own descriptions from verify_credentials' do
    user.update!(avatar_description: 'My face')

    get '/api/v1/accounts/verify_credentials', headers: auth

    expect(response.parsed_body).to include('avatar_description' => 'My face', 'header_description' => '')
  end
end
