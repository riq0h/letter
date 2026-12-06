# frozen_string_literal: true

require 'rails_helper'

# 管理ツール(bin/letter_manager.rb)のキャッシュクリーンアップ。その場では実行せず、ジョブとして積み、
# 毎時の実行と同じ同時実行の制限の下でワーカーに実行させる
RSpec.describe 'bin/letter_manager.rb cache cleanup' do # rubocop:disable RSpec/DescribeClass
  include ActiveJob::TestHelper

  # スクリプトのメソッドは、素のオブジェクトに付けて呼ぶ
  let(:tool) do
    path = Rails.root.join('bin/letter_manager.rb').to_s
    Object.new.extend(Module.new { module_eval(File.read(path), path) })
  end
  let(:printed) { [] }

  before do
    allow($stdout).to receive(:write) { |*parts| printed.concat(parts.map(&:to_s)) }
    allow(tool).to receive(:run_rails_command) { |code| run_in_process(code) }
    allow(tool).to receive(:safe_gets).and_return('y')
  end

  # rails runner の代わりに、管理ツールが作ったコードをこのプロセスで動かし、出力を返す
  def run_in_process(code)
    original = $stdout
    $stdout = StringIO.new
    Module.new.module_eval(code)
    $stdout.string
  ensure
    $stdout = original
  end

  it 'queues the cleanup for the workers instead of running it in the tool' do
    expect { tool.send(:run_cache_cleanup) }.to have_enqueued_job(CacheCleanupJob).exactly(:once)

    expect(printed.join).to include('キャッシュクリーンアップを積みました')
  end
end
