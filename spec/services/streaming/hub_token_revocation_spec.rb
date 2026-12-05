# frozen_string_literal: true

require 'rails_helper'

# 失効したトークンで開いたままの接続を切る
RSpec.describe Streaming::Hub do
  let(:hub) { described_class.new }
  let(:user) { create(:actor) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://localhost', confidential: false)
  end
  let(:transport) { double('transport', close: nil, send_text: nil) } # rubocop:disable RSpec/VerifiedDoubles
  let(:other_transport) { double('transport', close: nil, send_text: nil) } # rubocop:disable RSpec/VerifiedDoubles

  before do
    allow(hub).to receive(:ensure_thread)
    allow(Streaming::Listeners).to receive(:mark)
  end

  def token
    Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application, scopes: 'read')
  end

  def connect(access_token, transport)
    session = Streaming::Session.new(user: user, scopes: %w[read], transport: transport, access_token_id: access_token.id)
    hub.register(session)
    session
  end

  it 'closes the connection of a revoked token and leaves the others open' do
    revoked = token
    connect(revoked, transport)
    connect(token, other_transport)

    revoked.revoke
    hub.close_revoked_sessions

    expect(transport).to have_received(:close)
    expect(other_transport).not_to have_received(:close)
  end

  it 'closes the connections when every access is revoked at once' do
    connect(token, transport)

    user.revoke_access!
    hub.close_revoked_sessions

    expect(transport).to have_received(:close)
  end

  it 'closes the connection of a token that no longer exists' do
    deleted = token
    connect(deleted, transport)

    deleted.delete
    hub.close_revoked_sessions

    expect(transport).to have_received(:close)
  end

  it 'checks the tokens while running' do
    revoked = token
    connect(revoked, transport)
    revoked.revoke

    hub.send(:tick)

    expect(transport).to have_received(:close)
  end

  it 'gives the token of the request to the connection' do
    access_token = token
    connection = instance_double(Streaming::Connection, start: nil)
    allow(Streaming::Connection).to receive(:new).and_return(connection)
    allow(WebSocket::Driver).to receive(:websocket?).and_return(true)

    env = Rack::MockRequest.env_for('/api/v1/streaming', 'HTTP_AUTHORIZATION' => "Bearer #{access_token.token}",
                                                         'rack.hijack' => -> {})
    Streaming::Endpoint.call(env)

    expect(Streaming::Connection).to have_received(:new).with(env, hash_including(token: access_token))
  end
end
