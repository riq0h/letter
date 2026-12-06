# frozen_string_literal: true

require 'websocket/driver'

module Streaming
  # WebSocketの接続1本。Pumaから接続を引き取り(rack.hijack)、読み書きを自分のスレッドで行うので、
  # 接続している間もPumaのスレッドをふさがない
  class Connection
    # 途中のCloudflareは100秒やり取りが無い接続を切る
    PING_INTERVAL = 30
    # この間クライアントから何も届かなければ(pingへの応答も無ければ)切れたとみなす
    IDLE_TIMEOUT = 75
    READ_SIZE = 16 * 1024
    # 送れずに溜まったメッセージの数の上限。超えたら、受け取りが追いつかない接続として切る
    # (クライアントはつなぎ直して取り直す。Mastodonのストリーミングも、応答しない接続は切る)
    MAX_PENDING_MESSAGES = 1_000

    # websocket-driverが使う
    attr_reader :env, :url

    def initialize(env, user:, token:, protocol:, hub: Hub.instance)
      @env = env
      @url = "wss://#{env['HTTP_HOST']}#{env['PATH_INFO']}"
      @user = user
      @protocol = protocol
      @hub = hub
      @outbox = Thread::Queue.new
      @monitor = Monitor.new
      @closed = false
      @session = Session.new(user: user, scopes: token.scopes.to_a, transport: self, access_token_id: token.id,
                             on_change: -> { hub.subscriptions_changed })
    end

    def start
      @io = env['rack.hijack'].call
      @driver = WebSocket::Driver.rack(self, protocols: [@protocol].compact)
      @driver.on(:open) { opened }
      @driver.on(:message) { |event| @session.receive(event.data) }
      @driver.on(:close) { close }
      @last_seen = @last_ping = monotonic
      @monitor.synchronize { @driver.start }
      Thread.new { read_loop }.name = 'streaming-read'
      Thread.new { write_loop }.name = 'streaming-write'
    end

    # websocket-driverが送信に使う
    delegate :write, to: :@io

    # Sessionが送信に使う
    def send_text(text)
      return if @closed

      if @outbox.size >= MAX_PENDING_MESSAGES
        abort_slow_connection
      else
        @outbox << text
      end
    end

    def close
      @monitor.synchronize do
        return if @closed

        @closed = true
      end
      @hub.unregister(@session)
      @outbox << :close
      begin
        @monitor.synchronize { @driver.close }
      rescue StandardError => e
        # 相手が先に切れていると、閉じる合図(closeフレーム)を書けない。ソケットは下で必ず閉じる
        Rails.logger.debug { "📡 Streaming close frame not sent: #{e.class}: #{e.message}" }
      ensure
        close_socket
      end
      Rails.logger.info "📡 Streaming disconnected: user #{@user.id}"
    end

    private

    # ソケットを閉じて、書き込みで止まっている送信のスレッドを起こす。後片付け(close)はそのスレッドが行う
    def abort_slow_connection
      return if @aborting

      @aborting = true
      Rails.logger.warn "📡 Streaming disconnected a slow client: user #{@user.id} (#{@outbox.size} messages pending)"
      @io.close
    rescue IOError, SystemCallError
      nil
    end

    # 接続の始めに失敗したら、ハブに登録したままにせず閉じる。クエリはEndpointが読めることを確かめてある
    def opened
      @hub.register(@session)
      @session.open(Rack::Request.new(env).params)
      Rails.logger.info "📡 Streaming connected: user #{@user.id} (#{@hub.sessions.size} in this process)"
    rescue StandardError => e
      Rails.logger.error "📡 Streaming open error: #{e.class}: #{e.message}"
      close
    end

    def close_socket
      @io.close
    rescue IOError, SystemCallError
      nil
    end

    def read_loop
      until @closed
        data = @io.readpartial(READ_SIZE)
        @last_seen = monotonic
        Rails.application.executor.wrap { @monitor.synchronize { @driver.parse(data) } }
      end
    rescue IOError, SystemCallError
      nil
    rescue StandardError => e
      Rails.logger.error "📡 Streaming read error: #{e.class}: #{e.message}"
    ensure
      close
    end

    def write_loop
      until @closed
        message = @outbox.pop(timeout: [PING_INTERVAL - (monotonic - @last_ping), 0.1].max)
        break if message == :close

        @monitor.synchronize { @driver.text(message) } if message
        next if monotonic - @last_ping < PING_INTERVAL
        break if monotonic - @last_seen > IDLE_TIMEOUT

        @monitor.synchronize { @driver.ping }
        @last_ping = monotonic
      end
    rescue IOError, SystemCallError
      nil
    rescue StandardError => e
      Rails.logger.error "📡 Streaming write error: #{e.class}: #{e.message}"
    ensure
      close
    end

    def monotonic
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end
  end
end
