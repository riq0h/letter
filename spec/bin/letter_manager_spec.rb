# frozen_string_literal: true

require 'rails_helper'
require 'tmpdir'

RSpec.describe 'bin/letter_manager.rb' do # rubocop:disable RSpec/DescribeClass
  # スクリプトのメソッドはトップレベルに定義されるので、素のオブジェクトを通して呼ぶ
  let(:manager) { Object.new }
  let(:workdir) { Dir.mktmpdir('letter-manager-spec') }
  let(:cache_db) { File.join(workdir, 'storage', 'cache_test.sqlite3') }
  let(:commands) { [] }

  before do
    load Rails.root.join('bin/letter_manager.rb').to_s unless Object.private_method_defined?(:cleanup_and_start)

    FileUtils.mkdir_p(File.join(workdir, 'storage'))
    File.binwrite(cache_db, 'cache database contents')

    allow(manager).to receive(:puts)
    allow(manager).to receive(:sleep)
    allow(manager).to receive(:system) do |*args|
      commands << args.first.to_s
      true
    end
    allow(manager).to receive(:`) do |command|
      commands << command
      "actors objects activities schema_migrations solid_cache_entries\n"
    end
    allow(manager).to receive_messages(
      load_env_vars: { 'RAILS_ENV' => 'test', 'ACTIVITYPUB_DOMAIN' => 'letter.example', 'ACTIVITYPUB_PROTOCOL' => 'https' },
      check_solid_cache_status: true,
      check_solid_queue_in_puma_status: true
    )
  end

  after { FileUtils.remove_entry(workdir) }

  describe 'cleanup_and_start' do
    it 'アプリケーションの表が入ったキャッシュDBを消さず、作り直さない' do
      allow(manager).to receive(:docker_environment?).and_return(false)

      Dir.chdir(workdir) { manager.send(:cleanup_and_start) }

      expect(File.binread(cache_db)).to eq('cache database contents')
      expect(commands.grep(/sqlite3/)).to be_empty
      expect(commands.grep(/rails server -b/)).not_to be_empty
    end

    it 'Docker環境ではプロセスを止めず、何も実行しない' do
      allow(manager).to receive(:docker_environment?).and_return(true)

      Dir.chdir(workdir) { manager.send(:cleanup_and_start) }

      expect(commands).to be_empty
      expect(File.binread(cache_db)).to eq('cache database contents')
    end
  end
end
