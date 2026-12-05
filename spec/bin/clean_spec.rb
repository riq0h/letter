# frozen_string_literal: true

require 'spec_helper'
require 'fileutils'
require 'open3'
require 'tmpdir'

RSpec.describe 'bin/clean' do # rubocop:disable RSpec/DescribeClass
  let(:script) { File.expand_path('../../bin/clean', __dir__) }
  let(:workdir) { Dir.mktmpdir('clean-spec') }
  let(:stub_dir) { File.join(workdir, 'stubs') }
  let(:call_log) { File.join(workdir, 'calls.log') }
  let(:db_files) do
    %w[
      production.sqlite3 production.sqlite3-wal cache_production.sqlite3 queue_production.sqlite3
      development.sqlite3 development.sqlite3-wal cache_development.sqlite3 queue_development.sqlite3
      test.sqlite3 cache_test.sqlite3 queue_test.sqlite3
    ]
  end

  before do
    FileUtils.mkdir_p([File.join(workdir, 'storage'), File.join(workdir, 'bin'), File.join(workdir, 'db'), stub_dir])
    db_files.each { |name| File.write(File.join(workdir, 'storage', name), 'data') }

    # 実物のプロセス終了やgemの掃除が走らないよう、外部コマンドは呼び出しを記録するだけの代役に置き換える
    stub = "#!/bin/sh\necho \"$(basename \"$0\") $*\" >> '#{call_log}'\n"
    (%w[pkill pgrep bundle].map { |name| File.join(stub_dir, name) } + [File.join(workdir, 'bin', 'rails')]).each do |path|
      File.write(path, stub)
      File.chmod(0o755, path)
    end
  end

  after { FileUtils.remove_entry(workdir) }

  def run_clean(rails_env:, input:)
    env = { 'RAILS_ENV' => rails_env, 'PATH' => "#{stub_dir}:#{ENV.fetch('PATH')}" }
    Open3.capture2e(env, 'bash', script, stdin_data: input, chdir: workdir)
  end

  def remaining_files
    Dir.children(File.join(workdir, 'storage')).sort
  end

  it 'RAILS_ENV=production では何も消さず、何も終了させずに失敗で終わる' do
    _output, status = run_clean(rails_env: 'production', input: "yes\n")

    expect(status).not_to be_success
    expect(remaining_files).to eq(db_files.sort)
    expect(File).not_to exist(call_log)
  end

  it '確認に yes と答えなければ何も消さず、何も終了させない' do
    _output, status = run_clean(rails_env: 'development', input: "\n")

    expect(status).not_to be_success
    expect(remaining_files).to eq(db_files.sort)
    expect(File).not_to exist(call_log)
  end

  it 'yes と答えると開発・テスト用のデータベースだけを消し、本番用のファイルは残す' do
    run_clean(rails_env: 'development', input: "yes\n")

    expect(remaining_files).to eq(%w[cache_production.sqlite3 production.sqlite3 production.sqlite3-wal queue_production.sqlite3])
    expect(File.read(call_log)).to include('rails db:migrate')
  end
end
