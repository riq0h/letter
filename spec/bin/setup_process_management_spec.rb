# frozen_string_literal: true

require 'rails_helper'
require 'open3'
require 'tmpdir'

# bin/setup が起動の前に止めるプロセスの範囲。
# bin/setup を一時ディレクトリに写し、bin/rails を何もしない偽物に替えて動かす
RSpec.describe 'bin/setup process management' do # rubocop:disable RSpec/DescribeClass
  let(:dir) { Dir.mktmpdir('setup-process-spec') }
  let(:spawned) { [] }

  before do
    FileUtils.mkdir_p(File.join(dir, 'bin'))
    FileUtils.mkdir_p(File.join(dir, 'config'))
    FileUtils.mkdir_p(File.join(dir, 'tmp/pids'))
    FileUtils.cp(Rails.root.join('bin/setup'), File.join(dir, 'bin/setup'))
    FileUtils.touch(File.join(dir, 'config/cache.yml'))
    FileUtils.touch(File.join(dir, 'config/queue.yml'))
    File.write(File.join(dir, 'bin/rails'), "#!/bin/sh\nexit 0\n")
    File.chmod(0o755, File.join(dir, 'bin/rails'))
    File.write(File.join(dir, '.env'), "ACTIVITYPUB_DOMAIN=letter.example\n")
  end

  after do
    spawned.each do |pid|
      Process.kill('KILL', pid)
    rescue Errno::ESRCH
      nil
    end
    FileUtils.remove_entry(dir)
  end

  # コマンドラインが「rails server」に見える、何もしないプロセスを起動する
  def spawn_fake_server(chdir:)
    pid = Process.spawn('bash', '-c', "exec -a 'rails server' sleep 60", chdir: chdir)
    Process.detach(pid)
    spawned << pid
    pid
  end

  def run_setup
    env = { 'RAILS_ENV' => 'production', 'SECRET_KEY_BASE' => 'from-environment', 'RAILS_MASTER_KEY' => nil,
            'SKIP_BUNDLE_INSTALL' => 'true', 'SKIP_PROCESS_MANAGEMENT' => nil, 'SOLID_QUEUE_IN_PUMA' => 'true' }
    Open3.capture2e(env, RbConfig.ruby, File.join(dir, 'bin/setup'), '--skip-server', chdir: dir)
  end

  def alive?(pid)
    Process.kill(0, pid)
    true
  rescue Errno::ESRCH
    false
  end

  it 'stops the server that wrote its pid into tmp/pids/server.pid of this application' do
    pid = spawn_fake_server(chdir: dir)
    File.write(File.join(dir, 'tmp/pids/server.pid'), pid.to_s)

    output, status = run_setup

    expect(status).to be_success, output
    expect(alive?(pid)).to be(false)
  end

  it 'leaves a Rails server of another application running' do
    Dir.mktmpdir('other-app') do |other_dir|
      pid = spawn_fake_server(chdir: other_dir)

      output, status = run_setup

      expect(status).to be_success, output
      expect(alive?(pid)).to be(true)
    end
  end

  it 'leaves a process of another application running even when a stale pid file points at it' do
    Dir.mktmpdir('other-app') do |other_dir|
      pid = spawn_fake_server(chdir: other_dir)
      File.write(File.join(dir, 'tmp/pids/server.pid'), pid.to_s)

      output, status = run_setup

      expect(status).to be_success, output
      expect(alive?(pid)).to be(true)
    end
  end
end
