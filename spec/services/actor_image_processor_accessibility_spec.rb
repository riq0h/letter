# frozen_string_literal: true

require 'rails_helper'
require 'socket'

RSpec.describe ActorImageProcessor do
  describe '#remote_image_accessible?' do
    let(:processor) { described_class.new(create(:actor, :remote)) }

    # 手元のポートで、HEADに1回だけ答えるサーバ
    def answer_head(status_line, content_length)
      server = TCPServer.new('127.0.0.1', 0)
      thread = Thread.new do
        client = server.accept
        head = +''
        head << client.readpartial(4096) until head.include?("\r\n\r\n")
        client.write("#{status_line}\r\nConnection: close\r\nContent-Type: image/png\r\nContent-Length: #{content_length}\r\n\r\n")
        client.close
      end
      yield server.addr[1]
    ensure
      thread&.kill
      server&.close
    end

    before do
      allow(Resolv).to receive(:getaddresses).and_return(['127.0.0.1'])
      allow(processor).to receive(:validate_url_for_ssrf!).and_return(true)
      allow(OutboundHttp).to receive(:private_address?).and_return(false)
    end

    it 'takes a large avatar as reachable when the server answers the HEAD with 200' do
      answer_head('HTTP/1.1 200 OK', 5_000_000) do |port|
        expect(processor.send(:remote_image_accessible?, "http://media.example:#{port}/avatar.png")).to be(true)
      end
    end

    it 'takes an avatar as unreachable when the server answers 404' do
      answer_head('HTTP/1.1 404 Not Found', 0) do |port|
        expect(processor.send(:remote_image_accessible?, "http://media.example:#{port}/avatar.png")).to be(false)
      end
    end
  end
end
