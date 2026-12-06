# frozen_string_literal: true

require 'rails_helper'
require 'socket'
require 'zlib'

RSpec.describe OutboundHttp do
  # 手元のポートで1回だけ応答するサーバ。受け取ったリクエストの先頭(ヘッダーまで)を記録する
  def serve(*responses)
    server = TCPServer.new('127.0.0.1', 0)
    requests = []
    thread = Thread.new do
      responses.each do |response|
        client = server.accept
        head = +''
        head << client.readpartial(4096) until head.include?("\r\n\r\n")
        requests << head
        begin
          client.write(response)
        rescue Errno::EPIPE, Errno::ECONNRESET
          nil
        end
        client.close
      end
    end
    yield server.addr[1], requests
  ensure
    thread&.kill
    server&.close
  end

  def http_response(body, status: '200 OK', headers: {}, content_length: true)
    lines = ["HTTP/1.1 #{status}", 'Connection: close']
    lines << "Content-Length: #{body.bytesize}" if content_length
    headers.each { |name, value| lines << "#{name}: #{value}" }
    "#{lines.join("\r\n")}\r\n\r\n#{body}"
  end

  # 名前は手元のサーバを指すことにし、手元のアドレスへの接続を許す
  def resolve_to(*addresses)
    allow(Resolv).to receive(:getaddresses).and_return(addresses)
    allow(described_class).to receive(:private_address?).and_return(false)
  end

  describe '.request' do
    it 'connects to the address that was checked, keeping the host name, port and query in the request' do
      resolve_to('127.0.0.1')

      serve(http_response('hello', headers: { 'Content-Type' => 'text/plain' })) do |port, requests|
        response = described_class.get("http://files.example:#{port}/a?b=1", headers: { 'Accept' => 'text/plain' })

        expect(response).to have_attributes(code: 200, body: 'hello', success?: true, truncated?: false)
        expect(response.headers['content-type']).to eq('text/plain')
        expect(response.headers['Content-Type']).to eq('text/plain')
        expect(requests.first).to start_with("GET /a?b=1 HTTP/1.1\r\n")
        expect(requests.first).to match(/^Host: files\.example:#{port}\r$/i)
        expect(requests.first).to match(/^Accept: text\/plain\r$/i)
        expect(requests.first).to include("User-Agent: #{InstanceConfig.user_agent}\r\n")
      end
      expect(Resolv).to have_received(:getaddresses).with('files.example').once
    end

    it 'does not connect when the name resolves to an internal address' do
      allow(Resolv).to receive(:getaddresses).and_return(['10.0.0.5'])
      allow(Net::HTTP).to receive(:new)

      expect { described_class.get('https://internal.example/') }.to raise_error(OutboundHttp::BlockedAddressError)
      expect(Net::HTTP).not_to have_received(:new)
    end

    it 'does not connect when any of the addresses is internal' do
      allow(Resolv).to receive(:getaddresses).and_return(['93.184.216.34', '127.0.0.1'])
      allow(Net::HTTP).to receive(:new)

      expect { described_class.get('https://mixed.example/') }.to raise_error(OutboundHttp::BlockedAddressError)
      expect(Net::HTTP).not_to have_received(:new)
    end

    it 'refuses internal address literals, names that do not resolve and non-HTTP URLs' do
      allow(Resolv).to receive(:getaddresses).and_return([])

      ['http://127.0.0.1/', 'http://[::1]/', 'https://nowhere.example/', 'ftp://files.example/a', 'not a url'].each do |url|
        expect { described_class.get(url) }.to raise_error(OutboundHttp::BlockedAddressError), url
      end
    end

    it 'pins the connection to the checked address' do
      allow(Resolv).to receive(:getaddresses).and_return(['93.184.216.34'])
      http = Net::HTTP.new('files.example', 443)
      allow(Net::HTTP).to receive(:new).with('files.example', 443).and_return(http)
      allow(http).to receive(:start).and_raise(Errno::ECONNREFUSED)

      expect { described_class.get('https://files.example/a') }.to raise_error(Errno::ECONNREFUSED)
      expect(http.ipaddr).to eq('93.184.216.34')
      expect(http.use_ssl?).to be(true)
    end

    it 'tries the next address when the first one refuses the connection' do
      resolve_to('127.0.0.2', '127.0.0.1')

      serve(http_response('ok')) do |port, _requests|
        expect(described_class.get("http://files.example:#{port}/").body).to eq('ok')
      end
    end

    it 'tries the next address when connecting to the first one times out' do
      resolve_to('127.0.0.2', '127.0.0.1')
      opened = []
      allow(Net::HTTP).to receive(:new).and_wrap_original do |original, *args|
        http = original.call(*args)
        allow(http).to receive(:start).and_wrap_original do |start, &block|
          opened << [http.ipaddr, http.open_timeout]
          raise Net::OpenTimeout, 'execution expired' if http.ipaddr == '127.0.0.2'

          start.call(&block)
        end
        http
      end

      serve(http_response('ok')) do |port, _requests|
        expect(described_class.get("http://files.example:#{port}/", open_timeout: 8).body).to eq('ok')
      end
      expect(opened).to eq([['127.0.0.2', 8], ['127.0.0.1', OutboundHttp::NEXT_ADDRESS_OPEN_TIMEOUT]])
    end

    it 'raises the timeout when no address accepts the connection in time' do
      allow(Resolv).to receive(:getaddresses).and_return(['93.184.216.34', '93.184.216.35'])
      allow_any_instance_of(Net::HTTP).to receive(:start).and_raise(Net::OpenTimeout)

      expect { described_class.get('https://files.example/a') }.to raise_error(Net::OpenTimeout)
    end

    it 'does not compare the Content-Length of a HEAD response with the limit' do
      resolve_to('127.0.0.1')
      answer = "HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Type: image/png\r\nContent-Length: 5000000\r\n\r\n"

      serve(answer) do |port, requests|
        response = described_class.request(:head, "http://files.example:#{port}/avatar.png")

        expect(response).to have_attributes(code: 200, success?: true, truncated?: false)
        expect(response.body).to be_empty
        expect(response.headers['content-length']).to eq('5000000')
        expect(requests.first).to start_with("HEAD /avatar.png HTTP/1.1\r\n")
      end
    end

    it 'does not read a body whose Content-Length is over the limit' do
      resolve_to('127.0.0.1')

      serve(http_response('x' * 2000)) do |port, _requests|
        expect { described_class.get("http://files.example:#{port}/", max_body_size: 1000) }
          .to raise_error(OutboundHttp::BodyTooLargeError, /Content-Length 2000/)
      end
    end

    it 'stops reading a body without Content-Length once it is over the limit' do
      resolve_to('127.0.0.1')

      serve(http_response('x' * 500_000, content_length: false)) do |port, _requests|
        expect { described_class.get("http://files.example:#{port}/", max_body_size: 1000) }
          .to raise_error(OutboundHttp::BodyTooLargeError, /Body size exceeds/)
      end
    end

    it 'counts the size after decompression' do
      resolve_to('127.0.0.1')
      compressed = Zlib.gzip('x' * 500_000)

      serve(http_response(compressed, headers: { 'Content-Encoding' => 'gzip' })) do |port, _requests|
        expect(compressed.bytesize).to be < 1000
        expect { described_class.get("http://files.example:#{port}/", max_body_size: 1000) }
          .to raise_error(OutboundHttp::BodyTooLargeError, /Body size exceeds/)
      end
    end

    it 'returns a body within the limit after decompression' do
      resolve_to('127.0.0.1')

      serve(http_response(Zlib.gzip('{"a":1}'), headers: { 'Content-Encoding' => 'gzip' })) do |port, _requests|
        expect(described_class.get("http://files.example:#{port}/").body).to eq('{"a":1}')
      end
    end

    it 'returns the body in the character encoding the Content-Type names, and as bytes otherwise' do
      resolve_to('127.0.0.1')
      page = '<title>日本語のページ</title>'

      serve(http_response(page, headers: { 'Content-Type' => 'text/html; charset="UTF-8"' }),
            http_response(page, headers: { 'Content-Type' => 'text/html' }),
            http_response(page, headers: { 'Content-Type' => 'text/html; charset=no-such-charset' })) do |port, _requests|
        bodies = Array.new(3) { described_class.get("http://files.example:#{port}/").body }

        expect(bodies.map(&:encoding)).to eq([Encoding::UTF_8, Encoding::BINARY, Encoding::BINARY])
        expect(bodies.first).to eq(page)
        expect(bodies.map(&:b)).to all(eq(page.b))
      end
    end

    it 'returns the first part of a long body when asked to truncate' do
      resolve_to('127.0.0.1')

      serve(http_response("#{'a' * 1000}#{'b' * 500_000}")) do |port, _requests|
        response = described_class.get("http://files.example:#{port}/", max_body_size: 1000, truncate: true)

        expect(response.body).to eq('a' * 1000)
        expect(response).to be_truncated
      end
    end

    it 'writes a successful body to the given IO' do
      resolve_to('127.0.0.1')
      io = StringIO.new

      serve(http_response('video bytes')) do |port, _requests|
        response = described_class.get("http://files.example:#{port}/", to: io)

        expect(response.body).to be_nil
        expect(io.string).to eq('video bytes')
      end
    end

    it 'keeps an error page out of the given IO and reads only its beginning' do
      resolve_to('127.0.0.1')
      io = StringIO.new

      serve(http_response('e' * 500_000, status: '404 Not Found')) do |port, _requests|
        response = described_class.get("http://files.example:#{port}/", to: io, max_body_size: 10.megabytes)

        expect(response.code).to eq(404)
        expect(response.body.bytesize).to eq(OutboundHttp::ERROR_BODY_LIMIT)
        expect(io.string).to be_empty
      end
    end

    it 'sends a POST body' do
      resolve_to('127.0.0.1')

      serve(http_response('', status: '202 Accepted')) do |port, requests|
        response = described_class.request(:post, "http://files.example:#{port}/inbox?x=1",
                                           body: '{"a":1}', headers: { 'Content-Type' => 'application/activity+json' })

        expect(response.code).to eq(202)
        expect(response.message).to eq('Accepted')
        expect(requests.first).to start_with("POST /inbox?x=1 HTTP/1.1\r\n")
        expect(requests.first).to match(/^Content-Type: application\/activity\+json\r$/i)
      end
    end
  end

  describe '.host_header' do
    it 'adds the port only when it is not the default one' do
      expect(described_class.host_header('https://remote.example/inbox')).to eq('remote.example')
      expect(described_class.host_header('https://remote.example:443/inbox')).to eq('remote.example')
      expect(described_class.host_header('https://remote.example:8443/inbox')).to eq('remote.example:8443')
      expect(described_class.host_header('http://remote.example:3000/inbox')).to eq('remote.example:3000')
    end
  end
end
