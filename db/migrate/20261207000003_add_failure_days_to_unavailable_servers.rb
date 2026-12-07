# frozen_string_literal: true

# 配送に失敗した日の数(failure_days)と、最後に失敗した日(last_failure_on、UTC)。
# 配送を止めるかどうかを、失敗が続いた期間ではなく、失敗した日の数で決めるのに使う
# (MastodonのDeliveryFailureTrackerと同じ数え方。UnavailableServer)。
# 既にある記録は、今の状態(配送を止めているか)が変わらない値から始める:
# - 配送を止めている記録(最初と最後の失敗が14日以上離れている)は、14日以上
# - まだ止めていない記録は、13日以下(次に失敗した日に、多くても14日になる)
# どちらも、失敗のあった期間の日数と失敗の回数の小さい方をもとにする
class AddFailureDaysToUnavailableServers < ActiveRecord::Migration[8.0]
  STOPPED_DAYS = 14

  def up
    return unless table_exists?(:unavailable_servers)

    add_column :unavailable_servers, :failure_days, :integer, null: false, default: 0 unless column_exists?(:unavailable_servers, :failure_days)
    add_column :unavailable_servers, :last_failure_on, :date unless column_exists?(:unavailable_servers, :last_failure_on)

    execute(<<~SQL.squish)
      UPDATE unavailable_servers
      SET last_failure_on = date(last_error_at),
          failure_days = CASE
            WHEN julianday(last_error_at) - julianday(first_error_at) >= #{STOPPED_DAYS}
              THEN MAX(#{STOPPED_DAYS}, MIN(error_count, CAST(julianday(date(last_error_at)) - julianday(date(first_error_at)) AS INTEGER) + 1))
            ELSE MAX(1, MIN(#{STOPPED_DAYS - 1}, error_count, CAST(julianday(date(last_error_at)) - julianday(date(first_error_at)) AS INTEGER) + 1))
          END
      WHERE last_failure_on IS NULL
    SQL
  end

  def down
    return unless table_exists?(:unavailable_servers)

    remove_column :unavailable_servers, :last_failure_on if column_exists?(:unavailable_servers, :last_failure_on)
    remove_column :unavailable_servers, :failure_days if column_exists?(:unavailable_servers, :failure_days)
  end
end
