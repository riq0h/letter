# frozen_string_literal: true

require_relative 'accounts'
require_relative 'vapid_keys'

module LetterManager
  # 管理ツールの「状態の確認」。サーバが実際に使っている設定、3つのデータベース、ジョブのワーカー、
  # キャッシュ、VAPID の鍵を調べる。どれも読むだけで、書き込まない
  module StatusReport
    module_function

    def call
      {
        'config' => config,
        'databases' => databases,
        'jobs' => jobs,
        'cache' => cache,
        'vapid' => vapid,
        'accounts' => Accounts.list['accounts']
      }
    end

    def config
      activitypub = Rails.application.config.activitypub
      {
        'environment' => Rails.env.to_s,
        'domain' => activitypub.domain,
        'base_url' => activitypub.base_url,
        'storage' => Rails.application.config.active_storage.service.to_s
      }
    end

    # 3つのデータベースそれぞれにつながり、主な表があるか
    def databases
      {
        'primary' => table_check(ActiveRecord::Base, 'actors'),
        'queue' => table_check(SolidQueue::Record, 'solid_queue_jobs'),
        'cache' => table_check(SolidCache::Record, 'solid_cache_entries')
      }
    end

    # ジョブのワーカーは、動いている間 solid_queue_processes に生きている印(heartbeat)を書く。
    # プロセスの名前ではなく、この印で動いているかを見る(コンテナの中でも外でも同じに見える)
    def jobs
      alive = SolidQueue::Process.where(last_heartbeat_at: SolidQueue.process_alive_threshold.ago..)
      {
        'processes' => alive.group(:kind).count,
        'ready' => SolidQueue::ReadyExecution.count,
        'scheduled' => SolidQueue::ScheduledExecution.count,
        'failed' => SolidQueue::FailedExecution.count
      }
    rescue StandardError => e
      { 'error' => "#{e.class}: #{e.message}" }
    end

    def cache
      {
        'store' => Rails.cache.class.name,
        'entries' => (SolidCache::Entry.count if Rails.cache.class.name.include?('SolidCache'))
      }
    rescue StandardError => e
      { 'store' => Rails.cache.class.name, 'error' => "#{e.class}: #{e.message}" }
    end

    def vapid
      public_key = ENV['VAPID_PUBLIC_KEY'] || Rails.application.credentials.dig(:vapid, :public_key)
      private_key = ENV['VAPID_PRIVATE_KEY'] || Rails.application.credentials.dig(:vapid, :private_key)
      { 'problem' => VapidKeys.problem(public_key, private_key)&.to_s }
    end

    def table_check(model, table)
      model.connection_pool.with_connection do |connection|
        connection.table_exists?(table) ? { 'ok' => true } : { 'ok' => false, 'error' => "#{table} の表がありません" }
      end
    rescue StandardError => e
      { 'ok' => false, 'error' => "#{e.class}: #{e.message}" }
    end
  end
end
