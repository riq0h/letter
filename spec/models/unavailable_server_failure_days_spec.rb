# frozen_string_literal: true

require 'rails_helper'

# 配送を止めるかどうかは、失敗が続いた期間ではなく、配送に失敗した日の数で決める
# (MastodonのDeliveryFailureTrackerと同じ数え方で、日数は2倍の14日)
RSpec.describe UnavailableServer do
  include ActiveSupport::Testing::TimeHelpers

  let(:start) { Time.utc(2026, 3, 1, 12) }

  def fail_on(*days, domain: 'down.example', times: 1)
    days.each do |day|
      travel_to(start + day.days) { times.times { described_class.record_failure(domain, '503 - unavailable') } }
    end
  end

  it 'counts a day once, however many deliveries fail on it' do
    fail_on(0, times: 17)

    expect(described_class.find_by(domain: 'down.example')).to have_attributes(failure_days: 1, error_count: 17)
  end

  it 'keeps delivering until deliveries have failed on 14 days' do
    fail_on(*0..12)

    expect(described_class.unavailable?('down.example')).to be(false)

    fail_on(13)

    expect(described_class.unavailable?('down.example')).to be(true)
  end

  # たまにしか送らない相手のサーバでも、送るたびに失敗していれば止める
  it 'stops delivery to a server that is delivered to only every 10 days and fails every time' do
    fail_on(*(0..13).map { |n| n * 10 })

    expect(described_class.unavailable?('down.example')).to be(true)
  end

  it 'starts counting again after a success' do
    fail_on(*0..12)
    described_class.record_success('down.example')
    fail_on(13)

    expect(described_class.find_by(domain: 'down.example')).to have_attributes(failure_days: 1)
    expect(described_class.unavailable?('down.example')).to be(false)
  end

  it 'counts the days of each server on its own' do
    fail_on(*0..13)
    fail_on(13, domain: 'flaky.example')

    expect(described_class.unavailable?('flaky.example')).to be(false)
  end

  # 日はUTCで区切る(Mastodonと同じ)
  it 'counts two failures either side of midnight UTC as two days' do
    travel_to(Time.utc(2026, 3, 1, 23, 59)) { described_class.record_failure('down.example', 'Timeout: execution expired') }
    travel_to(Time.utc(2026, 3, 2, 0, 1)) { described_class.record_failure('down.example', 'Timeout: execution expired') }

    expect(described_class.find_by(domain: 'down.example')).to have_attributes(failure_days: 2)
  end

  it 'keeps a stopped server stopped when a later delivery fails again' do
    create(:unavailable_server, :stopped, domain: 'gone.example', last_error_at: 20.days.ago)

    described_class.record_failure('gone.example', '503 - unavailable')

    expect(described_class.unavailable?('gone.example')).to be(true)
  end
end
