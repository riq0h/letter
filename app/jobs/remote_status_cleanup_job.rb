# frozen_string_literal: true

# 保持期間(content_cache_retention_days)を過ぎた他サーバの投稿のうち、こちらの操作と関係の無いものを消す。
# 設定が0(既定)なら何もしない(Mastodonの Vacuum::StatusesVacuum と同じく、期間を設定したときだけ消す)。
# 何を残すかは RemoteStatusPurger が決める
class RemoteStatusCleanupJob < ApplicationJob
  queue_as :low_priority

  # 長引いた回と次の回が同じ投稿を並行して消さないよう、同時実行は1つまで
  limits_concurrency to: 1, key: 'remote_status_cleanup', duration: 2.hours

  def perform
    period = InstanceConfig.retention_period('content_cache_retention_days')
    return if period.nil?

    purged = RemoteStatusPurger.new(period.ago).purge
    Rails.logger.info "RemoteStatusCleanupJob: purged #{purged} remote statuses" if purged.positive?
  end
end
