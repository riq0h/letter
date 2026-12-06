# frozen_string_literal: true

require 'rails_helper'

# 長く送る機会の無かったサーバの古い失敗の記録は、次の失敗で「失敗し続けた期間」に数えない
RSpec.describe UnavailableServer do
  it 'does not stop delivery on one new failure long after an old one' do
    create(:unavailable_server, domain: 'recovered.example', first_error_at: 30.days.ago, last_error_at: 25.days.ago,
                                error_count: 9)

    server = described_class.record_failure('recovered.example', 'Timeout: execution expired')

    expect(server.first_error_at).to be > 1.minute.ago
    expect(server.error_count).to eq(1)
    expect(described_class.unavailable?('recovered.example')).to be(false)
  end

  it 'still stops delivery when failures keep coming for the whole period' do
    create(:unavailable_server, domain: 'down.example', first_error_at: 15.days.ago, last_error_at: 2.days.ago, error_count: 40)

    described_class.record_failure('down.example', '503 - unavailable')

    expect(described_class.unavailable?('down.example')).to be(true)
  end

  it 'keeps a server stopped when a late delivery attempt fails again' do
    create(:unavailable_server, domain: 'gone.example', first_error_at: 40.days.ago, last_error_at: 20.days.ago, error_count: 40)

    described_class.record_failure('gone.example', '503 - unavailable')

    expect(described_class.unavailable?('gone.example')).to be(true)
  end
end
