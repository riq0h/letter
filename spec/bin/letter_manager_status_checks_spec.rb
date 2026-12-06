# frozen_string_literal: true

require 'rails_helper'

# 管理スクリプトの Solid Cache / Solid Queue の状態確認
RSpec.describe 'bin/letter_manager.rb status checks' do # rubocop:disable RSpec/DescribeClass
  let(:manager) { Object.new }
  let(:printed) { [] }

  before do
    load Rails.root.join('bin/letter_manager.rb').to_s unless Object.private_method_defined?(:cleanup_and_start)
    allow(manager).to receive(:puts) { |*lines| printed.concat(lines.map(&:to_s)) }
  end

  it 'treats a cache that is not Solid Cache as working' do
    allow(manager).to receive(:run_rails_command).and_return("cache_ok|Solid Cache以外のキャッシュを使っています\n")

    expect(manager.send(:check_solid_cache_status)).to be(true)
  end

  it 'shows why the queue check failed' do
    allow(manager).to receive(:run_rails_command).and_return("queue_failed|ワーカーが見つかりません\n")

    expect(manager.send(:check_solid_queue_in_puma_status)).to be(false)
    expect(printed.join("\n")).to include('ワーカーが見つかりません')
  end

  it 'checks the queue without writing a job into it' do
    code = nil
    allow(manager).to receive(:run_rails_command) do |given|
      code = given
      'queue_ok'
    end

    expect(manager.send(:check_solid_queue_in_puma_status)).to be(true)
    expect(code).not_to match(/INSERT|DELETE/i)
  end
end
