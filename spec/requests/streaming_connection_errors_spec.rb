# frozen_string_literal: true

require 'rails_helper'
require 'socket'
require 'websocket/driver'

# ストリーミングの接続の始めと終わりの失敗
# - クエリを読めない接続は、接続を引き取る前に400で断る(引き取ってから失敗すると、ハブに登録したまま残る)
# - 相手が先に切れていて、閉じる合図を書けなくても、ソケットは閉じる
RSpec.describe 'Streaming connections that fail', type: :request do
  let!(:user) { create(:actor) }
  let(:access_token) do
    application = Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://localhost', confidential: false)
    Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application, scopes: 'read write')
  end
  let(:client_and_server) { UNIXSocket.pair }
  let(:client_io) { client_and_server.first }
  let(:server_io) { client_and_server.last }

  after do
    client_and_server.each { |io| io.close unless io.closed? }
    Streaming::Hub.reset!
  end

  def wait_until(timeout: 5)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
    sleep 0.05 until yield || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
  end

  def upgrade_env(path, key, extra = {})
    Rack::MockRequest.env_for(path, { 'HTTP_HOST' => 'test.example.com', 'HTTP_UPGRADE' => 'websocket',
                                      'HTTP_CONNECTION' => 'Upgrade', 'HTTP_SEC_WEBSOCKET_KEY' => key,
                                      'HTTP_SEC_WEBSOCKET_VERSION' => '13' }.merge(extra))
  end

  it 'refuses a connection whose query string cannot be read, before taking over the connection' do
    hijacked = false
    env = upgrade_env('/api/v1/streaming?stream=user&x=%E0%A4%A', 'dGhlIHNhbXBsZSBub25jZQ==',
                      'HTTP_AUTHORIZATION' => "Bearer #{access_token.token}",
                      'rack.hijack' => lambda {
                        hijacked = true
                        server_io
                      })

    status, = Streaming::Endpoint.call(env)

    expect(status).to eq(400)
    expect(hijacked).to be(false)
    expect(Streaming::Hub.instance.sessions).to be_empty
  end

  it 'closes the socket even when the closing handshake cannot be written' do
    buffer = StringIO.new
    socket = Struct.new(:url, :io) { delegate :write, to: :io }.new('wss://test.example.com/api/v1/streaming', buffer)
    client = WebSocket::Driver.client(socket, protocols: [access_token.token])
    client.start
    connection = nil
    allow(Streaming::Connection).to(receive(:new).and_wrap_original { |original, *args, **options| connection = original.call(*args, **options) })
    Streaming::Endpoint.call(upgrade_env('/api/v1/streaming', buffer.string[/Sec-WebSocket-Key: (\S+)/, 1],
                                         'HTTP_SEC_WEBSOCKET_PROTOCOL' => access_token.token,
                                         'rack.hijack' => -> { server_io }))
    wait_until { Streaming::Hub.instance.sessions.any? }

    # 相手が先に切れていると、閉じる合図(closeフレーム)の書き込みが失敗する
    allow_any_instance_of(WebSocket::Driver::Hybi).to receive(:close).and_raise(Errno::EPIPE)
    connection.close

    expect(server_io).to be_closed
    expect(Streaming::Hub.instance.sessions).to be_empty
  end
end
