# frozen_string_literal: true

require 'ipaddr'
require 'net/http'
require 'resolv'

# 他サーバへHTTPリクエストを1回送る共通の入口(MastodonのRequestにあたる)。
# - 名前を引いて得たアドレスを確かめ、確かめたそのアドレスへ接続する(MastodonのRequest::Socket.openと同じ)。
#   確かめた後に名前を引き直さないので、引くたびに答えを変える名前で内部のアドレスへ向けられない
# - 本文は、展開後の大きさを数えながら上限まで読む(Mastodonの body_with_limit・truncated_body と同じ)。
#   Content-Lengthが上限を超えていれば読まない。合計の時間では打ち切らない
# - 転送は追わない。追う側(SsrfProtection#ssrf_safe_get など)が、各段でこの入口を通す
module OutboundHttp
  class Error < StandardError; end
  # 内部のアドレス・引けない名前・http/https以外のURL
  class BlockedAddressError < Error; end
  # 本文が上限を超えた
  class BodyTooLargeError < Error; end

  # ActivityPub・WebFinger・NodeInfoなどの文書の上限(Mastodonの1MBの2倍)
  DEFAULT_MAX_BODY_SIZE = 2.megabytes
  # 成功以外の応答の本文は、使うとしてもログ用なので、ここまでしか読まない
  ERROR_BODY_LIMIT = 64.kilobytes
  OPEN_TIMEOUT = 10
  READ_TIMEOUT = 10
  # 1つの名前につき接続を試すアドレスの数(MastodonはIPv4・IPv6を2つずつ)
  MAX_ADDRESSES = 4
  # 2つ目以降のアドレスへの接続を待つ長さの上限
  NEXT_ADDRESS_OPEN_TIMEOUT = 5
  # 次のアドレスを試してよい失敗(接続できる前のもの。リクエストはまだ送っていない)
  CONNECT_ERRORS = [Errno::ECONNREFUSED, Errno::EHOSTUNREACH, Errno::ENETUNREACH, Errno::EADDRNOTAVAIL,
                    Net::OpenTimeout].freeze
  # 相手のサーバ側の事情で起きる失敗(接続できない・応答が無い・応答が壊れている・大きすぎるなど)。
  # こちらの不具合ではないので、ログはwarnまでにとどめる。SystemCallError・IOError は、接続と読み書きで
  # 起きるものとしてまとめて扱う。ファイル記述子の不足(Errno::EMFILE)のような、こちら側の事情による
  # OSのエラーも含むので、ログのクラス名で見分ける
  NETWORK_ERRORS = [Error, Timeout::Error, SocketError, SystemCallError, IOError, OpenSSL::SSL::SSLError,
                    Net::ProtocolError, Net::HTTPBadResponse, Zlib::Error].freeze
  DEFAULT_OPTIONS = { headers: {}, body: nil, open_timeout: OPEN_TIMEOUT, read_timeout: READ_TIMEOUT,
                      max_body_size: DEFAULT_MAX_BODY_SIZE, truncate: false, to: nil }.freeze
  REQUEST_CLASSES = { get: Net::HTTP::Get, head: Net::HTTP::Head, post: Net::HTTP::Post }.freeze

  # ヘッダーの名前の大文字・小文字を区別せずに引ける入れ物
  class Headers
    def initialize(headers = {})
      @headers = headers.to_h { |name, value| [name.to_s.downcase, Array(value).join(', ')] }
    end

    def [](name)
      @headers[name.to_s.downcase]
    end

    def to_h
      @headers.dup
    end

    delegate :to_s, to: :@headers
    alias inspect to_s
  end

  class Response
    attr_reader :code, :message, :headers, :body

    def initialize(code:, headers: {}, body: nil, message: nil, truncated: false)
      @code = code.to_i
      @message = message.to_s
      @headers = headers.is_a?(Headers) ? headers : Headers.new(headers)
      @body = body
      @truncated = truncated
    end

    def success?
      code.between?(200, 299)
    end

    # 本文を上限で切ったか
    def truncated?
      @truncated
    end
  end

  class << self
    def get(url, **)
      request(:get, url, **)
    end

    # 使えるオプションは DEFAULT_OPTIONS のとおり。
    # max_body_size を超える本文は BodyTooLargeError にする。truncate: true なら、そこで読むのをやめて
    # 読めた分を返す。to: にIOを渡すと、成功の応答の本文をそこへ書き、Responseのbodyはnilにする
    def request(method, url, **options)
      options.assert_valid_keys(*DEFAULT_OPTIONS.keys)
      options = DEFAULT_OPTIONS.merge(options)
      uri = parse_url(url)
      request = build_request(method, uri, options[:headers], options[:body])
      addresses = safe_addresses(uri.hostname)

      addresses.each_with_index do |address, index|
        open_timeout = index.zero? ? options[:open_timeout] : [options[:open_timeout], NEXT_ADDRESS_OPEN_TIMEOUT].min
        http = connection(uri, address, open_timeout, options[:read_timeout])
        return perform(http, request, **options.slice(:max_body_size, :truncate, :to))
      rescue *CONNECT_ERRORS
        raise if index == addresses.size - 1
      end
    end

    # Hostヘッダーと、署名の host に使う値。既定でないポートは付ける(RFC 9110)
    def host_header(url)
      uri = url.is_a?(URI::Generic) ? url : URI.parse(url.to_s)
      uri.port == uri.default_port ? uri.host : "#{uri.host}:#{uri.port}"
    end

    # 名前を引いて得たアドレス。1つでも内部のアドレスがあれば、どこにも接続しない
    def safe_addresses(host)
      addresses = resolve(host)
      raise BlockedAddressError, "no address for #{host}" if addresses.empty?
      raise BlockedAddressError, "#{host} resolves to a private address" if addresses.any? { |address| private_address?(address) }

      addresses.first(MAX_ADDRESSES)
    end

    def resolve(host)
      [IPAddr.new(host.to_s)]
    rescue IPAddr::InvalidAddressError
      begin
        Resolv.getaddresses(host.to_s).map { |address| IPAddr.new(address) }
      rescue Resolv::ResolvError, IPAddr::InvalidAddressError
        []
      end
    end

    def private_address?(address)
      SsrfProtection::PRIVATE_RANGES.any? { |range| range.include?(address) }
    end

    private

    def parse_url(url)
      uri = URI.parse(url.to_s)
      raise BlockedAddressError, "not an http(s) URL: #{url}" unless uri.is_a?(URI::HTTP) && uri.hostname.present?

      uri
    rescue URI::InvalidURIError
      raise BlockedAddressError, "invalid URL: #{url}"
    end

    def build_request(method, uri, headers, body)
      request = REQUEST_CLASSES.fetch(method).new(uri.request_uri)
      request['User-Agent'] = InstanceConfig.user_agent
      headers.each { |name, value| request[name] = value }
      request.body = body if body
      request
    end

    # 接続先を address に固定する。Hostヘッダー・SNI・証明書の確認には、元のホスト名が使われる
    def connection(uri, address, open_timeout, read_timeout)
      http = Net::HTTP.new(uri.hostname, uri.port)
      http.use_ssl = uri.scheme == 'https'
      http.ipaddr = address.to_s
      http.open_timeout = open_timeout
      http.read_timeout = read_timeout
      http.write_timeout = read_timeout
      # 本文を読んでいる途中の失敗でやり直すと、読めた分が二重になる
      http.max_retries = 0
      http
    end

    # 上限で読むのをやめるときは、残りの本文を読まずに接続ごと閉じる
    def perform(http, request, max_body_size:, truncate:, to:)
      reader = nil
      http.start do
        catch(:stop_reading) do
          http.request(request) do |response|
            reader = BodyReader.new(response, max_body_size: max_body_size, truncate: truncate, to: to,
                                              body_expected: request.response_body_permitted?)
            reader.read
          end
        end
      end
      reader.to_response
    end
  end

  # 応答の本文を、展開後の大きさを数えながら読む
  class BodyReader
    def initialize(response, max_body_size:, truncate:, to:, body_expected: true)
      @response = response
      @body_expected = body_expected
      @success = response.is_a?(Net::HTTPSuccess)
      @limit = @success ? max_body_size : [max_body_size, ERROR_BODY_LIMIT].min
      @truncate = truncate || !@success
      @sink = (to if @success)
      @body = String.new(encoding: Encoding::BINARY)
      @size = 0
      @truncated = false
    end

    # HEADの応答に本文は無い。Content-Lengthは実体の大きさを表すだけなので、上限と比べない
    def read
      return unless @body_expected

      length = @response.content_length
      raise BodyTooLargeError, "Content-Length #{length} exceeds limit of #{@limit}" if !@truncate && length && length > @limit

      @response.read_body { |chunk| append(chunk) }
    end

    def to_response
      headers = {}
      @response.each_header { |name, value| headers[name] = value }
      Response.new(code: @response.code, message: @response.message, headers: headers,
                   body: (@body.force_encoding(body_encoding) unless @sink), truncated: @truncated)
    end

    private

    # Content-Typeが文字コードを名乗っていれば、本文をその文字コードの文字列として返す。
    # 名乗っていなければバイト列のまま(Mastodonの truncated_body と同じ)
    def body_encoding
      charset = @response.type_params['charset'].to_s.delete('"')
      charset.present? ? Encoding.find(charset) : Encoding::BINARY
    rescue StandardError
      Encoding::BINARY
    end

    def append(chunk)
      room = @limit - @size
      @size += chunk.bytesize
      if chunk.bytesize <= room
        write(chunk)
        return
      end
      raise BodyTooLargeError, "Body size exceeds limit of #{@limit}" unless @truncate

      write(chunk.byteslice(0, room))
      @truncated = true
      throw :stop_reading
    end

    def write(chunk)
      @sink ? @sink.write(chunk) : @body << chunk
    end
  end
end
