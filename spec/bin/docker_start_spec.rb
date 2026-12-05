# frozen_string_literal: true

require 'rails_helper'
require 'tmpdir'

# bin/docker-start(コンテナのCMD)が、停止の合図を Puma と Solid Queue の両方へ伝えること。
# bundle を偽物に差し替え、起動・受けた合図・PIDをファイルに書かせて確かめる
RSpec.describe 'bin/docker-start', type: :task do
  let(:dir) { Dir.mktmpdir }
  let(:web) { File.join(dir, 'exec_rails_server_-b_0.0.0.0') }
  let(:jobs) { File.join(dir, 'exec_bin_jobs') }

  before do
    # FAKE_IGNORE_TERM に含まれる名前のプロセスは TERM を無視する(止まらないプロセスの代わり)
    File.write(File.join(dir, 'bundle'), <<~SH)
      #!/bin/bash
      name="$(echo "$*" | tr ' /' '__')"
      log="#{dir}/$name"
      if [[ ",${FAKE_IGNORE_TERM:-}," == *",$name,"* ]]; then
        trap '' TERM
      else
        trap 'echo term >> "$log"; exit 0' TERM
      fi
      echo $$ > "$log.pid"
      echo start >> "$log"
      while true; do sleep 0.05; done
    SH
    File.chmod(0o755, File.join(dir, 'bundle'))
  end

  after { FileUtils.remove_entry(dir) }

  def start(env = {})
    base = { 'PATH' => "#{dir}:#{ENV.fetch('PATH')}", 'SOLID_QUEUE_IN_PUMA' => 'false' }
    Process.spawn(base.merge(env), Rails.root.join('bin/docker-start').to_s, out: File::NULL, err: File::NULL)
  end

  def wait_until(timeout: 10)
    deadline = Time.current + timeout
    sleep 0.05 until yield || Time.current > deadline
  end

  def exit_status(pid, timeout: 10)
    deadline = Time.current + timeout
    loop do
      _, status = Process.waitpid2(pid, Process::WNOHANG)
      return status.exitstatus if status
      raise 'bin/docker-start did not exit' if Time.current > deadline

      sleep 0.05
    end
  end

  def alive?(pid)
    Process.kill(0, pid)
    true
  rescue Errno::ESRCH
    false
  end

  it 'passes SIGTERM to both processes and exits cleanly after both have stopped' do
    pid = start
    wait_until { File.exist?(web) && File.exist?(jobs) }

    Process.kill('TERM', pid)

    expect(exit_status(pid)).to eq(0)
    expect([File.read(web), File.read(jobs)]).to all(include('term'))
  end

  it 'stops the other process and exits with an error when one of them dies' do
    pid = start
    wait_until { File.exist?("#{web}.pid") && File.exist?(jobs) }

    Process.kill('KILL', File.read("#{web}.pid").to_i)

    expect(exit_status(pid)).to eq(1)
    expect(File.read(jobs)).to include('term')
  end

  it 'kills a process that does not stop within the timeout' do
    pid = start('FAKE_IGNORE_TERM' => 'exec_bin_jobs', 'DOCKER_START_STOP_TIMEOUT' => '1')
    wait_until { File.exist?("#{web}.pid") && File.exist?("#{jobs}.pid") }
    jobs_pid = File.read("#{jobs}.pid").to_i

    Process.kill('KILL', File.read("#{web}.pid").to_i)

    expect(exit_status(pid, timeout: 5)).to eq(1)
    expect(alive?(jobs_pid)).to be(false)
  end

  it 'starts only Puma when Solid Queue runs inside Puma' do
    pid = start('SOLID_QUEUE_IN_PUMA' => 'true')
    wait_until { File.exist?(web) }

    Process.kill('TERM', pid)

    expect(exit_status(pid)).to eq(0)
    expect(File.exist?(jobs)).to be(false)
  end
end
