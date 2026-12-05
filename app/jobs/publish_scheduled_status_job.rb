# frozen_string_literal: true

# 予約投稿を1件公開する。積むのは ScheduledStatusesSchedulerJob
class PublishScheduledStatusJob < ApplicationJob
  queue_as :default

  retry_on StandardError, wait: :polynomially_longer, attempts: 3

  def perform(scheduled_status_id)
    scheduled_status = ScheduledStatus.find_by(id: scheduled_status_id)
    # 公開済みか、取り消された予約
    return unless scheduled_status
    # 積んだ後で時刻が先へ変えられた予約。新しい時刻が近づいたら、定期の確認が積み直す
    return unless scheduled_status.due?

    scheduled_status.publish!
  end
end
