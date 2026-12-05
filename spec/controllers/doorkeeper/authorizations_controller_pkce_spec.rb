# frozen_string_literal: true

require 'rails_helper'

# 認可のときに送られたPKCEのcode_challengeを、認可コードと一緒に記録する
RSpec.describe Doorkeeper::AuthorizationsController, type: :controller do
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback', scopes: 'read')
  end
  let(:params) do
    { client_id: application.uid, redirect_uri: application.redirect_uri, response_type: 'code', scope: 'read',
      code_challenge: 'E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM' }
  end

  before do
    session[:current_user_id] = owner.id
    session[:web_session_id] = WebSession.activate(owner)
  end

  it 'keeps the S256 code_challenge with the authorization code' do
    post :create, params: params.merge(code_challenge_method: 'S256')

    grant = Doorkeeper::AccessGrant.last
    expect(grant.code_challenge).to eq(params[:code_challenge])
    expect(grant.code_challenge_method).to eq('S256')
  end

  it 'refuses the plain method' do
    post :create, params: params.merge(code_challenge_method: 'plain')

    expect(Doorkeeper::AccessGrant.count).to eq(0)
  end
end
