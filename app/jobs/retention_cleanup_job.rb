# frozen_string_literal: true

# 保持期間を過ぎた記録を消す。どれも設定が0(既定)なら消さない。
# - リンクプレビュー(link_preview_retention_days): 表示にも取得にも使われなくなってからの日数
# - ハッシュタグの日ごとの利用数(tag_history_retention_days): Mastodonの Trends::History は14日で消える
# - 失敗したジョブ(failed_job_retention_days): 失敗してからの日数
class RetentionCleanupJob < ApplicationJob
  queue_as :low_priority

  BATCH_SIZE = 500

  # 段階ごとに例外を受け止め、前の段階で失敗しても後の段階は実行する
  def perform
    %i[cleanup_link_previews cleanup_tag_histories cleanup_failed_jobs].each do |stage|
      send(stage)
    rescue StandardError => e
      Rails.logger.error "RetentionCleanupJob #{stage} failed: #{e.message}"
      Rails.logger.error e.backtrace.first(5).join("\n")
    end
  end

  private

  def cleanup_link_previews
    period = InstanceConfig.retention_period('link_preview_retention_days')
    return if period.nil?

    removed = delete_in_batches(LinkPreview.where(updated_at: ...period.ago))
    Rails.logger.info "RetentionCleanupJob: removed #{removed} link previews" if removed.positive?
  end

  def cleanup_tag_histories
    period = InstanceConfig.retention_period('tag_history_retention_days')
    return if period.nil?

    removed = delete_in_batches(TagUsageHistory.where(date: ...period.ago.to_date))
    Rails.logger.info "RetentionCleanupJob: removed #{removed} tag usage histories" if removed.positive?
  end

  # 失敗の記録と、その元のジョブの行を消す。ジョブの行を指す記録を先に消す
  def cleanup_failed_jobs
    period = InstanceConfig.retention_period('failed_job_retention_days')
    return if period.nil?

    removed = 0
    loop do
      rows = SolidQueue::FailedExecution.where(created_at: ...period.ago).limit(BATCH_SIZE).pluck(:id, :job_id)
      break if rows.empty?

      job_ids = rows.map(&:last)
      SolidQueue::FailedExecution.transaction do
        SolidQueue::FailedExecution.where(id: rows.map(&:first)).delete_all
        SolidQueue::RecurringExecution.where(job_id: job_ids).delete_all
        SolidQueue::BatchExecution.where(job_id: job_ids).delete_all
        SolidQueue::Job.where(id: job_ids).delete_all
      end
      removed += rows.size
    end
    Rails.logger.info "RetentionCleanupJob: removed #{removed} failed jobs" if removed.positive?
  end

  # 1回の書き込みを短くするため、区切って消す
  def delete_in_batches(scope)
    removed = 0
    loop do
      deleted = scope.limit(BATCH_SIZE).delete_all
      removed += deleted
      break if deleted < BATCH_SIZE
    end
    removed
  end
end
