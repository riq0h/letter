# frozen_string_literal: true

require 'rails_helper'

# Web(/login)のログインは、サーバ側の記録(WebSession)が残っている間だけ有効
RSpec.describe 'Web login sessions', type: :request do
  let!(:user) { create(:actor, username: 'owner', local: true, password: 'correct-horse-battery') }
  let(:cookie_name) { Rails.application.config.session_options[:key] }

  def log_in
    post '/login', params: { username: 'owner', password: 'correct-horse-battery' }
  end

  def replay(cookie)
    cookies[cookie_name] = cookie
    get '/config'
  end

  it 'records the login and lets the session in' do
    expect { log_in }.to change(WebSession.where(actor: user), :count).by(1)

    get '/config'

    expect(response).to have_http_status(:ok)
  end

  it 'rejects a copy of the cookie after logging out' do
    log_in
    copied = cookies[cookie_name]

    delete '/logout'
    replay(copied)

    expect(WebSession.where(actor: user)).to be_empty
    expect(response).to redirect_to('/login')
  end

  it 'keeps the other logins when one logs out' do
    log_in
    first = cookies[cookie_name]
    cookies.delete(cookie_name)
    log_in

    delete '/logout'
    replay(first)

    expect(response).to have_http_status(:ok)
  end

  it 'ends every login when the password changes' do
    log_in
    copied = cookies[cookie_name]

    user.update!(password: 'another-long-password')
    replay(copied)

    expect(response).to redirect_to('/login')
  end

  it 'does not end the logins when something other than the password changes' do
    log_in

    user.update!(display_name: 'Renamed')
    get '/config'

    expect(response).to have_http_status(:ok)
  end

  it 'rejects a login older than its lifetime' do
    log_in
    WebSession.where(actor: user).update_all(created_at: (WebSession::LIFETIME + 1.day).ago)

    get '/config'

    expect(response).to redirect_to('/login')
  end

  it 'rejects a cookie that has only the user id' do
    log_in
    WebSession.where(actor: user).delete_all

    get '/config'

    expect(response).to redirect_to('/login')
  end

  it 'asks to log in again before authorizing an app once the login is gone' do
    application = Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback',
                                                  scopes: 'read', confidential: false)
    log_in
    WebSession.where(actor: user).delete_all

    get '/oauth/authorize', params: { client_id: application.uid, redirect_uri: application.redirect_uri,
                                      response_type: 'code', scope: 'read' }

    expect(response).to redirect_to('/login')
  end

  it 'keeps only the newest logins' do
    stub_const('WebSession::MAX_PER_ACTOR', 2)

    ids = Array.new(3) { WebSession.activate(user) }

    expect(WebSession.where(actor: user).pluck(:session_id)).to match_array(ids.last(2))
  end
end
