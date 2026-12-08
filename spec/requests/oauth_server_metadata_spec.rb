# frozen_string_literal: true

require 'rails_helper'

# OAuthの認可サーバの情報(RFC 8414)。クライアントはこれを読み、S256があればPKCEでログインする。
# 載せた口で、アプリの登録からPKCEでのトークンの取得までが通ることを確かめる
RSpec.describe 'GET /.well-known/oauth-authorization-server' do # rubocop:disable RSpec/DescribeClass
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:redirect_uri) { 'org.example.app://callback' }
  let(:base_url) { Rails.application.config.activitypub.base_url }

  def metadata
    get '/.well-known/oauth-authorization-server', headers: { 'Origin' => 'https://client.example' }
    expect(response).to have_http_status(:ok)
    response.parsed_body
  end

  def path_of(url)
    expect(url).to start_with("#{base_url}/")
    URI.parse(url).path
  end

  it 'answers a browser client of another origin and tells it to use PKCE with S256' do
    document = metadata

    expect(response.headers['Access-Control-Allow-Origin']).to eq('*')
    expect(document).to include(
      'issuer' => "#{base_url}/",
      'code_challenge_methods_supported' => ['S256'],
      'response_types_supported' => ['code'],
      'token_endpoint_auth_methods_supported' => %w[client_secret_basic client_secret_post]
    )
    expect(document['grant_types_supported']).to contain_exactly('authorization_code', 'client_credentials', 'refresh_token')
    expect(document['scopes_supported']).to include('read', 'write', 'follow', 'push', 'profile', 'write:blocks')
    expect(document.keys).not_to include('userinfo_endpoint', 'prompt_values_supported')
  end

  it 'lists the endpoints that register an app and give it a token for a PKCE authorization' do
    document = metadata

    post path_of(document['app_registration_endpoint']),
         params: { client_name: 'Client', redirect_uris: redirect_uri, scopes: 'read' }
    expect(response).to be_successful
    application = Doorkeeper::Application.find_by!(uid: response.parsed_body['client_id'])

    get path_of(document['authorization_endpoint']),
        params: { client_id: application.uid, redirect_uri: redirect_uri, response_type: 'code', scope: 'read' }
    expect(response).to redirect_to('/login')

    verifier = SecureRandom.urlsafe_base64(48)
    grant = Doorkeeper::AccessGrant.create!(
      resource_owner_id: owner.id, application: application, scopes: 'read', redirect_uri: redirect_uri, expires_in: 600,
      code_challenge: Base64.urlsafe_encode64(Digest::SHA256.digest(verifier), padding: false), code_challenge_method: 'S256'
    )
    post path_of(document['token_endpoint']),
         params: { grant_type: 'authorization_code', code: grant.token, redirect_uri: redirect_uri,
                   client_id: application.uid, client_secret: application.secret, code_verifier: verifier }
    expect(response).to have_http_status(:ok)
    token = response.parsed_body['access_token']

    post path_of(document['revocation_endpoint']),
         params: { token: token, client_id: application.uid, client_secret: application.secret }
    expect(response).to have_http_status(:ok)
    expect(Doorkeeper::AccessToken.find_by(token: token)).to be_revoked
  end
end
