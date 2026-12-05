# frozen_string_literal: true

require 'rails_helper'

# ログインの試行回数の上限(Mastodonの throttle_login_attempts の2倍)
RSpec.describe 'Login attempt limits', type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let(:store) { ActiveSupport::Cache::MemoryStore.new }

  before do
    create(:actor, local: true, username: 'alice', password: 'correct-horse-1')
    allow(Rails).to receive(:cache).and_return(store)
  end

  def attempt(username: 'alice', password: 'wrong-password', ip: '203.0.113.10')
    post '/login', params: { username: username, password: password }, env: { 'REMOTE_ADDR' => ip }
  end

  it 'refuses further attempts from one address once the limit is reached' do
    SessionsController::LOGIN_ATTEMPTS_PER_IP.times { |i| attempt(username: "nobody#{i}") }
    expect(response).to have_http_status(:unprocessable_content)

    attempt(password: 'correct-horse-1')

    expect(response).to have_http_status(:too_many_requests)
    expect(response.body).to include(I18n.t('auth.too_many_attempts'))
  end

  it 'counts each address separately' do
    SessionsController::LOGIN_ATTEMPTS_PER_IP.times { |i| attempt(username: "nobody#{i}") }

    attempt(password: 'correct-horse-1', ip: '198.51.100.20')

    expect(response).to redirect_to(config_path)
  end

  it 'refuses further attempts for one username from any address once the limit is reached' do
    SessionsController::LOGIN_ATTEMPTS_PER_USERNAME.times { |i| attempt(username: 'Alice ', ip: "203.0.113.#{i + 1}") }

    attempt(password: 'correct-horse-1', ip: '198.51.100.20')

    expect(response).to have_http_status(:too_many_requests)
  end

  it 'counts IPv6 addresses in the same /64 together' do
    SessionsController::LOGIN_ATTEMPTS_PER_IP.times { |i| attempt(username: "nobody#{i}", ip: "2001:db8::#{(i + 1).to_s(16)}") }

    attempt(username: 'someone', ip: '2001:db8::ffff')

    expect(response).to have_http_status(:too_many_requests)
  end

  it 'accepts attempts again once the window has passed' do
    SessionsController::LOGIN_ATTEMPTS_PER_IP.times { |i| attempt(username: "nobody#{i}") }

    travel(5.minutes + 1.second) { attempt(username: 'someone') }

    expect(response).to have_http_status(:unprocessable_content)
  end

  it 'does not count attempts without a username against a shared username bucket' do
    SessionsController::LOGIN_ATTEMPTS_PER_USERNAME.times { |i| attempt(username: '', ip: "203.0.113.#{i + 1}") }

    attempt(username: ' ', ip: '198.51.100.20')

    expect(response).to have_http_status(:unprocessable_content)
  end
end
