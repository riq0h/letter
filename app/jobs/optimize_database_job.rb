# frozen_string_literal: true

# SQLiteのプランナが使う統計(sqlite_stat1)を、3つのデータベースで新しくするジョブ。
# config/recurring.yml で1日1回実行する。
# PRAGMA optimize は、統計の無い索引がある表と、統計を取ったときから行数が大きく変わった表だけを
# ANALYZEする。接続を開いたままのアプリケーションに、SQLiteが定期的な実行を勧めている
class OptimizeDatabaseJob < ApplicationJob
  queue_as :low_priority

  # 1つの索引につき読む行数の目安。表をすべて読まずに統計を取り、大きな表でも短い時間で終える
  ANALYSIS_LIMIT = 1000
  # 0x00002: 必要な表をANALYZEする。0x10000: この接続で問い合わせていない表も調べる
  OPTIMIZE_MASK = 0x10002

  # データベースごとに例外を受け止め、1つで失敗してもほかのデータベースは実行する
  def perform
    sqlite_pools.each do |pool|
      optimize(pool)
    rescue StandardError => e
      Rails.logger.error "OptimizeDatabaseJob failed for #{pool.db_config.name}: #{e.message}"
    end
  end

  private

  def sqlite_pools
    ActiveRecord::Base.connection_handler.connection_pools(:writing)
                      .select { |pool| pool.db_config.adapter == 'sqlite3' }
                      .uniq { |pool| pool.db_config.database }
  end

  def optimize(pool)
    pool.with_connection do |connection|
      connection.execute("PRAGMA analysis_limit = #{ANALYSIS_LIMIT}")
      connection.execute("PRAGMA optimize = #{OPTIMIZE_MASK}")
    ensure
      # 接続はプールに戻って使い回されるので、上限を既定(無制限)に戻す
      connection.execute('PRAGMA analysis_limit = 0')
    end
  end
end
