# frozen_string_literal: true

require 'rails_helper'
require 'tmpdir'

# 管理ツール(bin/letter_manager.rb)の操作を、本当に bin/rails runner の子プロセスで行う。
# 本番のRailsは、起動時のログ(「ActivityPub configured …」「VAPID keys configured …」)を標準出力に出す。
# 子プロセスが起動時に同じ行を標準出力に出すようにして、それに惑わされずに結果を読むことを確かめる
RSpec.describe 'bin/letter_manager.rb with Rails in a child process' do # rubocop:disable RSpec/DescribeClass
  # 子プロセスから見えるように、データはトランザクションに入れずに書き、終わったら消す
  self.use_transactional_tests = false

  let(:tool) do
    path = Rails.root.join('bin/letter_manager.rb').to_s
    Object.new.extend(Module.new { module_eval(File.read(path), path) })
  end
  let(:output) { +'' }

  around do |example|
    Dir.mktmpdir('letter-manager-boot-log') do |dir|
      boot_log = File.join(dir, 'boot_log.rb')
      File.write(boot_log, <<~RUBY)
        STDOUT.puts 'ActivityPub configured for domain: letter.example'
        STDOUT.puts 'VAPID keys configured for Web Push notifications'
      RUBY
      original = ENV.fetch('RUBYOPT', nil)
      ENV['RUBYOPT'] = "-r#{boot_log} #{original}".strip
      example.run
    ensure
      ENV['RUBYOPT'] = original
    end
  end

  before do
    allow($stdout).to receive(:write) { |*text| output << text.join }
    # 子プロセスの環境を、作業ディレクトリの .env ではなくこのテストの環境にする
    allow(tool).to receive(:load_env_vars).and_return({})
  end

  after { Actor.local.where(username: %w[quietowl]).find_each(&:destroy!) }

  it 'changes the password and goes on to the access tokens' do
    actor = create(:actor, username: 'quietowl', password: 'old-password-1')
    allow(tool).to receive(:safe_gets).and_return('quietowl', 'new-password-2', 'new-password-2', 'n')

    tool.send(:change_password)

    expect(output).to include('パスワードを変更しました')
    expect(tool).to have_received(:safe_gets).with(/アクセストークンを失効させますか/)
    expect(actor.reload.authenticate('new-password-2')).to be_truthy
  end

  it 'does not create a second account of this server' do
    create(:actor, username: 'quietowl')
    allow(tool).to receive(:safe_gets).and_return(nil)

    tool.send(:create_account)

    expect(output).to include('すでにあります', 'quietowl')
    expect(tool).not_to have_received(:safe_gets)
    expect(Actor.local.count).to eq(1)
  end

  it 'reports the state of the server, with https when ACTIVITYPUB_PROTOCOL is left empty' do
    original = ENV.fetch('ACTIVITYPUB_PROTOCOL', nil)
    ENV['ACTIVITYPUB_PROTOCOL'] = ''
    report = tool.send(:run_operation, 'status')

    expect(report['databases'].values).to all(include('ok' => true))
    expect(report['config']['base_url']).to start_with('https://')
  ensure
    ENV['ACTIVITYPUB_PROTOCOL'] = original
  end
end
