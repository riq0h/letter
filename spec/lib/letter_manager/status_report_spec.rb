# frozen_string_literal: true

require 'rails_helper'
require Rails.root.join('lib/letter_manager/operations').to_s

# 管理ツールの「状態の確認」
RSpec.describe LetterManager::StatusReport do
  def report
    LetterManager::Operations.call('status')
  end

  def register_process(kind, heartbeat_at)
    SolidQueue::Process.create!(kind: kind, name: "#{kind.downcase}-#{SecureRandom.hex(4)}", pid: 4242, hostname: 'letter.example',
                                last_heartbeat_at: heartbeat_at)
  end

  it 'reaches the tables of the three databases' do
    expect(report['databases']).to eq('primary' => { 'ok' => true }, 'queue' => { 'ok' => true }, 'cache' => { 'ok' => true })
  end

  it 'reports a database that cannot be used, and goes on with the rest' do
    allow(SolidCache::Record).to receive(:connection_pool).and_raise(ActiveRecord::ConnectionNotEstablished, 'no cache database')

    databases = report['databases']

    expect(databases['cache']).to include('ok' => false, 'error' => a_string_including('no cache database'))
    expect(databases['primary']).to eq('ok' => true)
  end

  it 'counts only the job processes that are still sending their heartbeat' do
    register_process('Worker', 1.minute.ago)
    register_process('Worker', 1.minute.ago)
    register_process('Worker', 1.hour.ago)
    register_process('Dispatcher', 1.minute.ago)

    expect(report['jobs']['processes']).to eq('Worker' => 2, 'Dispatcher' => 1)
  end

  it 'shows the values the server uses' do
    config = report['config']

    expect(config).to include('environment' => 'test', 'domain' => Rails.application.config.activitypub.domain)
    expect(config['base_url']).to eq(Rails.application.config.activitypub.base_url)
  end

  it 'lists the accounts of this server' do
    create(:actor, username: 'quietowl')
    create(:actor, :remote)

    expect(report['accounts'].pluck('username')).to eq(['quietowl'])
  end

  describe 'the VAPID keys' do
    let(:keys) { LetterManager::VapidKeys.generate }

    before { allow(ENV).to receive(:[]).and_call_original }

    def with_keys(public_key, private_key)
      allow(ENV).to receive(:[]).with('VAPID_PUBLIC_KEY').and_return(public_key)
      allow(ENV).to receive(:[]).with('VAPID_PRIVATE_KEY').and_return(private_key)
      report['vapid']
    end

    it 'accepts a pair made by the tool' do
      expect(with_keys(keys['VAPID_PUBLIC_KEY'], keys['VAPID_PRIVATE_KEY'])).to eq('problem' => nil)
    end

    it 'finds a public key that does not belong to the private key' do
      other = LetterManager::VapidKeys.generate

      expect(with_keys(other['VAPID_PUBLIC_KEY'], keys['VAPID_PRIVATE_KEY'])).to eq('problem' => 'mismatch')
    end

    it 'finds keys in a form the server cannot read' do
      raw_private = Base64.urlsafe_encode64(OpenSSL::PKey::EC.generate('prime256v1').private_key.to_s(2), padding: false)

      expect(with_keys(keys['VAPID_PUBLIC_KEY'], raw_private)).to eq('problem' => 'unreadable')
    end
  end
end
