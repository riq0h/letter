# frozen_string_literal: true

require 'rails_helper'

# アプリの連携の取り消しと、すべての連携の失効
RSpec.describe 'Revoking app access', type: :request do
  let!(:user) { create(:actor, username: 'owner', local: true, password: 'correct-horse-battery') }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Push Client', redirect_uri: 'https://app.example/callback',
                                    scopes: 'read write follow push', confidential: false)
  end
  let(:other_application) do
    Doorkeeper::Application.create!(name: 'Other Client', redirect_uri: 'https://other.example/callback',
                                    scopes: 'read write follow push', confidential: false)
  end

  def token_for(app)
    Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: app, scopes: 'read write follow push')
  end

  def subscribe(token)
    create(:web_push_subscription, actor: user, access_token: token,
                                   endpoint: "https://push.example/endpoint/#{token.id}")
  end

  describe 'DELETE /oauth/authorized_applications/:id' do
    before { post '/login', params: { username: 'owner', password: 'correct-horse-battery' } }

    it 'lists the authorized apps' do
      token_for(application)

      get '/oauth/authorized_applications'

      expect(response).to have_http_status(:ok)
      expect(response.body).to include('Push Client')
    end

    it 'revokes the tokens of the app and deletes their push subscriptions' do
      token = token_for(application)
      other_token = token_for(other_application)
      subscribe(token)
      kept = subscribe(other_token)

      delete "/oauth/authorized_applications/#{application.id}"

      expect(token.reload).to be_revoked
      expect(other_token.reload).not_to be_revoked
      expect(WebPushSubscription.pluck(:id)).to eq([kept.id])
    end
  end

  describe Actor, '#revoke_access!' do
    it 'revokes every token and grant and deletes the push subscriptions' do
      tokens = [token_for(application), token_for(other_application)]
      tokens.each { |token| subscribe(token) }
      grant = Doorkeeper::AccessGrant.create!(resource_owner_id: user.id, application: application, expires_in: 600,
                                              redirect_uri: application.redirect_uri, scopes: 'read')

      expect(user.revoke_access!).to eq(2)

      expect(tokens.map { |token| token.reload.revoked? }).to all(be(true))
      expect(grant.reload).to be_revoked
      expect(WebPushSubscription.where(actor: user)).to be_empty
    end
  end
end
