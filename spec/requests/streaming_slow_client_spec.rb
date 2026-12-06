# frozen_string_literal: true

require 'rails_helper'
require 'socket'
require 'websocket/driver'

# 受け取りが追いつかない接続は、送れずに溜まったメッセージが上限を超えたら切る。
# 送信待ちのメッセージがプロセスの中に溜まり続けない
RSpec.describe 'Streaming to a client that does not read', type: :request do
  let!(:user) { create(:actor) }
  let(:access_token) do
    application = Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://localhost', confidential: false)
    Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application, scopes: 'read write')
  end
  let(:client_io) { client_and_server.first }
  let(:client_and_server) { UNIXSocket.pair }

  after do
    client_io.close unless client_io.closed?
    Streaming::Hub.reset!
  end

  def wait_until(timeout: 5)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
    sleep 0.05 until yield || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
  end

  # WebSocketのハンドシェイクだけをして、あとはサーバからの通信を読まないクライアント。サーバ側の接続を返す
  def connect
    buffer = StringIO.new
    socket = Struct.new(:url, :io) { delegate :write, to: :io }.new('wss://test.example.com/api/v1/streaming', buffer)
    driver = WebSocket::Driver.client(socket, protocols: [access_token.token])
    opened = false
    driver.on(:open) { opened = true }
    driver.start
    socket.io = client_io

    connection = accept(buffer.string[/Sec-WebSocket-Key: (\S+)/, 1])
    # ハンドシェイクの応答だけは読む
    wait_until { opened || (client_io.wait_readable(0.1) && driver.parse(client_io.read_nonblock(16_384)) && opened) }
    expect(opened).to be(true)
    connection
  end

  # サーバが接続を引き取る。作られた接続(Streaming::Connection)を返す
  def accept(key)
    connection = nil
    allow(Streaming::Connection).to(receive(:new).and_wrap_original { |original, *args, **options| connection = original.call(*args, **options) })
    Streaming::Endpoint.call(Rack::MockRequest.env_for('/api/v1/streaming',
                                                       'HTTP_HOST' => 'test.example.com', 'HTTP_UPGRADE' => 'websocket',
                                                       'HTTP_CONNECTION' => 'Upgrade', 'HTTP_SEC_WEBSOCKET_KEY' => key,
                                                       'HTTP_SEC_WEBSOCKET_VERSION' => '13',
                                                       'HTTP_SEC_WEBSOCKET_PROTOCOL' => access_token.token,
                                                       'rack.hijack' => -> { client_and_server.last }))
    connection
  end

  it 'disconnects the client once too many messages are waiting to be sent' do
    stub_const('Streaming::Connection::MAX_PENDING_MESSAGES', 5)
    connection = connect
    wait_until { Streaming::Hub.instance.sessions.any? }
    expect(Streaming::Hub.instance.sessions.size).to eq(1)

    # ソケットの送信の余地を埋めて送信のスレッドを止め、そのあいだにメッセージを溜める
    message = 'x' * 100_000
    100.times do
      connection.send_text(message)
      break if Streaming::Hub.instance.sessions.empty?

      sleep 0.01
    end
    wait_until { Streaming::Hub.instance.sessions.empty? }

    expect(Streaming::Hub.instance.sessions).to be_empty
  end
end
