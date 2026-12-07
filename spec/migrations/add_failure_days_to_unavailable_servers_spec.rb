# frozen_string_literal: true

require 'rails_helper'
require Rails.root.join('db/migrate/20261207000003_add_failure_days_to_unavailable_servers.rb')

RSpec.describe AddFailureDaysToUnavailableServers do
  let(:connection) { ActiveRecord::Base.connection }

  def migrate(direction, on: connection)
    migration = described_class.new
    migration.verbose = false
    migration.exec_migration(on, direction)
  end

  # 列を足す前から在った記録
  def existing_record(domain, first_error_at:, last_error_at:, error_count:)
    connection.execute(<<~SQL.squish)
      INSERT INTO unavailable_servers (domain, reason, first_error_at, last_error_at, error_count, auto_detected, created_at, updated_at)
      VALUES (#{connection.quote(domain)}, 'error', #{connection.quote(first_error_at.utc.to_fs(:db))},
              #{connection.quote(last_error_at.utc.to_fs(:db))}, #{error_count}, 1, '2026-01-01 00:00:00', '2026-01-01 00:00:00')
    SQL
  end

  def migrated(domain)
    UnavailableServer.reset_column_information
    UnavailableServer.find_by!(domain: domain)
  end

  after do
    migrate(:up)
    UnavailableServer.reset_column_information
  end

  it 'can be rolled back and applied again, and applying twice changes nothing' do
    migrate(:down)
    expect(connection.column_exists?(:unavailable_servers, :failure_days)).to be false
    expect(connection.column_exists?(:unavailable_servers, :last_failure_on)).to be false

    2.times { migrate(:up) }
    expect(connection.columns(:unavailable_servers).find { |column| column.name == 'failure_days' })
      .to have_attributes(null: false, default: '0')
    expect(connection.column_exists?(:unavailable_servers, :last_failure_on, :date)).to be true
  end

  describe 'records that existed before' do
    before { migrate(:down) }

    it 'keeps a server stopped that delivery had been stopped for' do
      existing_record('down.example', first_error_at: Time.utc(2026, 3, 1, 8), last_error_at: Time.utc(2026, 3, 20, 9), error_count: 60)

      migrate(:up)

      expect(migrated('down.example')).to have_attributes(failure_days: 20, last_failure_on: Date.new(2026, 3, 20), unavailable?: true)
    end

    it 'keeps a stopped server stopped even when few failures were counted' do
      existing_record('quiet.example', first_error_at: Time.utc(2026, 3, 1, 8), last_error_at: Time.utc(2026, 3, 20, 9), error_count: 5)

      migrate(:up)

      expect(migrated('quiet.example')).to have_attributes(failure_days: 14, unavailable?: true)
    end

    it 'starts a server that was still delivered to from the days its failures spanned' do
      existing_record('flaky.example', first_error_at: Time.utc(2026, 3, 1, 8), last_error_at: Time.utc(2026, 3, 5, 9), error_count: 40)

      migrate(:up)

      expect(migrated('flaky.example')).to have_attributes(failure_days: 5, last_failure_on: Date.new(2026, 3, 5), unavailable?: false)
    end

    it 'does not count more days than failures' do
      existing_record('once.example', first_error_at: Time.utc(2026, 3, 1, 8), last_error_at: Time.utc(2026, 3, 9, 9), error_count: 2)

      migrate(:up)

      expect(migrated('once.example')).to have_attributes(failure_days: 2, unavailable?: false)
    end

    it 'does not stop a server by the migration alone' do
      existing_record('edge.example', first_error_at: Time.utc(2026, 3, 1, 23, 59), last_error_at: Time.utc(2026, 3, 15, 23, 58),
                                      error_count: 90)

      migrate(:up)

      expect(migrated('edge.example')).to have_attributes(failure_days: 13, unavailable?: false)
    end

    it 'leaves the days counted since alone when applied again' do
      existing_record('flaky.example', first_error_at: Time.utc(2026, 3, 1, 8), last_error_at: Time.utc(2026, 3, 5, 9), error_count: 40)
      migrate(:up)
      migrated('flaky.example').update!(failure_days: 9)

      migrate(:up)

      expect(migrated('flaky.example')).to have_attributes(failure_days: 9)
    end
  end

  it 'does nothing on a database without the table' do
    database = SQLite3::Database.new(':memory:')
    other = ActiveRecord::ConnectionAdapters::SQLite3Adapter.new(database, nil, {}, { adapter: 'sqlite3', database: ':memory:' })

    expect { migrate(:up, on: other) }.not_to raise_error
    expect { migrate(:down, on: other) }.not_to raise_error
    expect(other.tables).to be_empty
  ensure
    other&.disconnect!
  end
end
