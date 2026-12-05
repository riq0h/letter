# frozen_string_literal: true

require 'rails_helper'
require Rails.root.join('lib/host_allowlist')

# 受け付けるHostヘッダを、このサーバのドメインに限る
RSpec.describe HostAllowlist do
  let(:env) { { 'ACTIVITYPUB_DOMAIN' => 'letter.example' } }
  let(:app) do
    ActionDispatch::HostAuthorization.new(
      ->(_env) { [200, {}, ['OK']] }, described_class.hosts(env),
      exclude: ->(request) { described_class.excluded?(request) }
    )
  end

  def status_for(path, host)
    app.call(Rack::MockRequest.env_for(path, 'HTTP_HOST' => host)).first
  end

  it 'lists the domain of the server' do
    expect(described_class.hosts(env)).to eq(['letter.example'])
  end

  it 'adds the alternate domains and drops ports' do
    hosts = described_class.hosts('ACTIVITYPUB_DOMAIN' => 'localhost:3002', 'ALTERNATE_DOMAINS' => 'alt.example, other.example')

    expect(hosts).to eq(%w[localhost alt.example other.example])
  end

  it 'lists nothing when the domain is not set' do
    expect(described_class.hosts({})).to eq([])
  end

  it 'lets requests for the domain through' do
    expect(status_for('/api/v1/timelines/home', 'letter.example')).to eq(200)
    expect(status_for('/api/v1/timelines/home', 'LETTER.example:443')).to eq(200)
  end

  it 'refuses requests for another host' do
    expect(status_for('/api/v1/timelines/home', 'attacker.example')).to eq(403)
  end

  it 'answers the health check whatever the host' do
    expect(status_for('/up', 'localhost:3001')).to eq(200)
  end

  # 手前のnginxが /assets/ に上流の名前(letter_app)をHostとして渡しても、表示が崩れない
  it 'serves public assets whatever the host, but nothing else' do
    expect(status_for('/assets/application-0123abcd.css', 'letter_app')).to eq(200)
    expect(status_for('/assets', 'letter_app')).to eq(403)
    expect(status_for('/config', 'letter_app')).to eq(403)
  end

  it 'is what production uses' do
    source = Rails.root.join('config/environments/production.rb').read

    expect(source).to include('config.hosts.concat(HostAllowlist.hosts)')
  end
end
