# frozen_string_literal: true

# 公開の時刻が近い予約投稿を拾い、その時刻に公開するジョブを積む
# (MastodonのScheduler::ScheduledStatusesSchedulerと同じ)。
# 時刻を変えた予約や、公開に失敗した予約も、次の実行で拾う。
# 同じ予約のジョブが重なっても、公開するのは1回だけ(PublishScheduledStatusOrganizer)
class ScheduledStatusesSchedulerJob < ApplicationJob
  queue_as :default

  def perform
    ScheduledStatus.where(scheduled_at: ..ScheduledStatus::MINIMUM_OFFSET.from_now).find_each do |scheduled_status|
      PublishScheduledStatusJob.set(wait_until: scheduled_status.scheduled_at).perform_later(scheduled_status.id)
    end
  end
end
