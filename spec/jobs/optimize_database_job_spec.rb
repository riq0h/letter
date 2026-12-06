# frozen_string_literal: true

require 'rails_helper'

RSpec.describe OptimizeDatabaseJob do
  def capture_sql(&)
    statements = []
    callback = lambda do |_name, _start, _finish, _id, payload|
      statements << [payload[:connection].pool.db_config.name, payload[:sql]]
    end
    ActiveSupport::Notifications.subscribed(callback, 'sql.active_record', &)
    statements
  end

  # テスト環境では Solid Queue がキュー用のデータベースへ接続しないので、本番と同じく接続を張っておく。
  # キャッシュ用のデータベースは、そこに置くモデルを読み込むと接続される
  def with_queue_database
    HomeFeedEntry.connection_pool
    owner = 'OptimizeDatabaseJobSpecQueue'
    ActiveRecord::Base.connection_handler.establish_connection(
      ActiveRecord::Base.configurations.configs_for(env_name: 'test', name: 'queue'), owner_name: owner
    )
    yield
  ensure
    ActiveRecord::Base.connection_handler.remove_connection_pool(owner)
  end

  it 'runs PRAGMA optimize on the primary, queue and cache databases' do
    statements = with_queue_database { capture_sql { described_class.perform_now } }
    optimized = statements.select { |_name, sql| sql.start_with?('PRAGMA optimize') }.map(&:first)

    expect(optimized).to match_array(%w[primary queue cache])
  end

  it 'collects statistics for a table whose indexes have none' do
    connection = ActiveRecord::Base.connection
    Array.new(20) { |i| Tag.create!(name: "optimize#{i}") }
    connection.execute('ANALYZE tags')
    connection.execute("DELETE FROM sqlite_stat1 WHERE tbl = 'tags'")
    # sqlite_stat1 を直接書き換えたので、読み込み済みの統計を読み直させる
    connection.execute('ANALYZE sqlite_schema')

    described_class.perform_now

    expect(connection.select_value("SELECT COUNT(*) FROM sqlite_stat1 WHERE tbl = 'tags'")).to be_positive
  end

  it 'restores the analysis limit of the pooled connection' do
    described_class.perform_now

    expect(ActiveRecord::Base.connection.select_value('PRAGMA analysis_limit')).to eq(0)
  end

  it 'continues with the other databases when one fails' do
    failed = false
    allow(Rails.logger).to receive(:error)
    allow_any_instance_of(ActiveRecord::ConnectionAdapters::SQLite3Adapter).to receive(:execute).and_wrap_original do |original, sql, *args|
      if sql.start_with?('PRAGMA optimize') && !failed
        failed = true
        raise ActiveRecord::StatementInvalid, 'database is locked'
      end
      original.call(sql, *args)
    end

    statements = with_queue_database { capture_sql { described_class.perform_now } }

    expect(statements.count { |_name, sql| sql.start_with?('PRAGMA optimize') }).to eq(2)
    expect(Rails.logger).to have_received(:error).with(/OptimizeDatabaseJob failed/)
  end

  it 'is scheduled once a day in the low priority queue' do
    options = YAML.load_file(Rails.root.join('config/recurring.yml'), aliases: true).dig('production', 'optimize_database')
    task = SolidQueue::RecurringTask.from_configuration('optimize_database', **options.symbolize_keys)

    expect(task).to be_valid
    expect(task).to have_attributes(class_name: 'OptimizeDatabaseJob', queue_name: 'low_priority')
    expect(options['schedule']).to match(/\Aat \d+:\d+am every day\z/)
  end
end
