# frozen_string_literal: true

require 'rails_helper'
require Rails.root.join('lib/trusted_proxy_list').to_s

RSpec.describe TrustedProxyList do
  # nginx(コンテナから見るとブリッジのアドレス)の手前に Cloudflare がいるときのヘッダ
  def remote_ip_with(proxies)
    app = ->(env) { [200, {}, [ActionDispatch::Request.new(env).remote_ip]] }
    env = Rack::MockRequest.env_for('/', 'REMOTE_ADDR' => '172.17.0.1',
                                         'HTTP_X_FORWARDED_FOR' => '192.0.2.44, 173.245.48.10')
    ActionDispatch::RemoteIp.new(app, true, proxies).call(env)[2].first
  end

  it 'keeps the default trusted proxies and adds the given ranges' do
    list = described_class.build('173.245.48.0/20, 2400:cb00::/32 198.51.100.7')

    expect(list).to include(*ActionDispatch::RemoteIp::TRUSTED_PROXIES)
    expect(%w[173.245.48.10 2400:cb00::1 198.51.100.7].map { |ip| list.any? { |range| range.include?(IPAddr.new(ip)) } })
      .to all(be(true))
  end

  it 'makes remote_ip the client in front of the listed proxies' do
    expect(remote_ip_with(ActionDispatch::RemoteIp::TRUSTED_PROXIES)).to eq('173.245.48.10')
    expect(remote_ip_with(described_class.build('173.245.48.0/20'))).to eq('192.0.2.44')
  end

  it 'skips items that are not addresses instead of failing to boot' do
    list = nil

    expect { list = described_class.build('not-an-address, 198.51.100.7') }.to output(/not-an-address/).to_stderr
    expect(list.size).to eq(ActionDispatch::RemoteIp::TRUSTED_PROXIES.size + 1)
  end
end
