# frozen_string_literal: true

require 'rails_helper'
require 'open3'
require 'tmpdir'

# bin/setup(コンテナの起動のたびに entrypoint が実行する)の SECRET_KEY_BASE とアセットの扱い。
# bin/setup を一時ディレクトリに写し、bin/rails を「呼ばれた引数と SECRET_KEY_BASE を記録するだけ」の偽物に替えて動かす
RSpec.describe 'bin/setup' do # rubocop:disable RSpec/DescribeClass
  let(:dir) { Dir.mktmpdir('setup-spec') }
  let(:calls_log) { File.join(dir, 'rails_calls.log') }

  before do
    FileUtils.mkdir_p(File.join(dir, 'bin'))
    FileUtils.mkdir_p(File.join(dir, 'config'))
    FileUtils.cp(Rails.root.join('bin/setup'), File.join(dir, 'bin/setup'))
    # 設定ファイルがあれば、作りに行かない
    FileUtils.touch(File.join(dir, 'config/cache.yml'))
    FileUtils.touch(File.join(dir, 'config/queue.yml'))
    File.write(File.join(dir, 'bin/rails'), <<~SH)
      #!/bin/sh
      echo "$* ${SECRET_KEY_BASE:-none}" >> "#{calls_log}"
      if [ "$1" = "assets:precompile" ]; then exit "${FAKE_PRECOMPILE_STATUS:-0}"; fi
      exit 0
    SH
    File.chmod(0o755, File.join(dir, 'bin/rails'))
  end

  after { FileUtils.remove_entry(dir) }

  def run_setup(env = {})
    base = { 'RAILS_ENV' => 'production', 'SECRET_KEY_BASE' => nil, 'RAILS_MASTER_KEY' => nil,
             'SKIP_BUNDLE_INSTALL' => 'true', 'SKIP_PROCESS_MANAGEMENT' => 'true' }
    Open3.capture2e(base.merge(env), RbConfig.ruby, File.join(dir, 'bin/setup'), '--skip-server', chdir: dir)
  end

  def rails_calls
    File.exist?(calls_log) ? File.readlines(calls_log, chomp: true) : []
  end

  it 'stops in production when SECRET_KEY_BASE is set nowhere, before touching the databases' do
    File.write(File.join(dir, '.env'), "ACTIVITYPUB_DOMAIN=letter.example\n")

    output, status = run_setup

    expect(status.exitstatus).to eq(1), output
    expect(output).to include('SECRET_KEY_BASEが設定されていません')
    expect(rails_calls).to be_empty
  end

  it 'uses the SECRET_KEY_BASE written in .env instead of a throwaway one' do
    File.write(File.join(dir, '.env'), "ACTIVITYPUB_DOMAIN=letter.example\nSECRET_KEY_BASE=from-env-file\n")

    output, status = run_setup

    expect(status).to be_success, output
    expect(rails_calls).to include('db:prepare from-env-file', 'assets:precompile from-env-file')
  end

  it 'writes a new SECRET_KEY_BASE into a new production .env that only its owner can read' do
    output, status = run_setup

    expect(status).to be_success, output
    secret = File.read(File.join(dir, '.env'))[/^SECRET_KEY_BASE=(\h{128})$/, 1]
    expect(secret).to be_present
    expect(File.stat(File.join(dir, '.env')).mode & 0o777).to eq(0o600)
    expect(rails_calls).to include("db:prepare #{secret}")
  end

  it 'goes on with the previous assets when the precompilation fails' do
    File.write(File.join(dir, '.env'), "SECRET_KEY_BASE=from-env-file\n")

    output, status = run_setup('FAKE_PRECOMPILE_STATUS' => '1')

    expect(status).to be_success, output
    expect(output).to include('アセットのプリコンパイルに失敗しました')
  end
end
