# frozen_string_literal: true

require 'rails_helper'

# 公開の投稿を他サーバの全文検索に載せてよいか(indexable)。見つけやすさ(discoverable)とは別の設定で、
# 既定は載せない。クライアントからは update_credentials の indexable で変える(Mastodonと同じ)
RSpec.describe 'The indexable setting of the account', type: :request do
  let(:user) { create(:actor, discoverable: true) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Test App', redirect_uri: 'https://localhost', confidential: false)
  end
  let(:access_token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application,
                                    scopes: 'read write follow', expires_in: 2.hours)
  end
  let(:auth) { { 'Authorization' => "Bearer #{access_token.token}" } }

  it 'is off by default and shown with the account settings' do
    get '/api/v1/accounts/verify_credentials', headers: auth

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body['indexable']).to be(false)
    expect(response.parsed_body['source']).to include('indexable' => false, 'discoverable' => true)
  end

  it 'is turned on by the client, and the change is sent to other servers', :memory_cache do
    expect { patch '/api/v1/accounts/update_credentials', params: { indexable: 'true' }, headers: auth }
      .to have_enqueued_job(SendProfileUpdateJob).with(user.id)

    expect(response).to have_http_status(:ok)
    expect(user.reload.indexable).to be(true)
    expect(user.to_activitypub['indexable']).to be(true)
    expect(response.parsed_body['source']['indexable']).to be(true)
  end
end
