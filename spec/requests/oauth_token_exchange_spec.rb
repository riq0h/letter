# frozen_string_literal: true

require 'rails_helper'

# 認可コードをトークンに換えるときに、アプリの秘密(client_secret)とPKCEのcode_verifierを確かめる(Mastodonと同じ)
RSpec.describe 'POST /oauth/token with an authorization code' do # rubocop:disable RSpec/DescribeClass
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:redirect_uri) { 'org.example.app://callback' }
  let(:application) do
    post '/api/v1/apps', params: { client_name: 'Client', redirect_uris: redirect_uri, scopes: 'read write' }
    Doorkeeper::Application.find_by!(uid: response.parsed_body['client_id'])
  end
  let(:verifier) { SecureRandom.urlsafe_base64(48) }

  def grant(**attributes)
    Doorkeeper::AccessGrant.create!(resource_owner_id: owner.id, application: application, scopes: 'read',
                                    redirect_uri: redirect_uri, expires_in: 600, **attributes)
  end

  def exchange(grant, **params)
    post '/oauth/token', params: { grant_type: 'authorization_code', code: grant.token, redirect_uri: redirect_uri,
                                   client_id: application.uid, **params }
  end

  it 'does not issue a token to a newly registered app without its client_secret' do
    exchange(grant)

    expect(response).to have_http_status(:unauthorized)
    expect(Doorkeeper::AccessToken.count).to eq(0)
  end

  it 'issues a token with the client_secret' do
    exchange(grant, client_secret: application.secret)

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body['access_token']).to be_present
  end

  context 'when the authorization was asked with a code_challenge' do
    let(:pkce_grant) do
      grant(code_challenge: Base64.urlsafe_encode64(Digest::SHA256.digest(verifier), padding: false), code_challenge_method: 'S256')
    end

    it 'does not issue a token without the code_verifier' do
      exchange(pkce_grant, client_secret: application.secret)

      expect(response).to have_http_status(:bad_request)
      expect(Doorkeeper::AccessToken.count).to eq(0)
    end

    it 'does not issue a token for another code_verifier' do
      exchange(pkce_grant, client_secret: application.secret, code_verifier: SecureRandom.urlsafe_base64(48))

      expect(response).to have_http_status(:bad_request)
      expect(Doorkeeper::AccessToken.count).to eq(0)
    end

    it 'issues a token for the matching code_verifier' do
      exchange(pkce_grant, client_secret: application.secret, code_verifier: verifier)

      expect(response).to have_http_status(:ok)
    end
  end
end
