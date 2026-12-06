# frozen_string_literal: true

class SendActivityJob < ApplicationJob
  queue_as :default

  retry_on Net::OpenTimeout, Net::ReadTimeout, wait: :polynomially_longer, attempts: 3
  discard_on ActiveRecord::RecordNotFound

  # Activity配信ジョブ。配送を止めているサーバの扱い・成否の記録・送り直し・並べて送ることは InboxDelivery
  # @param activity_id [String] 送信するActivityのID
  # @param target_inboxes [Array<String>] 配信先Inbox URLの配列
  def perform(activity_id, target_inboxes)
    @activity = Activity.find(activity_id)
    # 配送内容は宛先によらず同じなので1回だけ組み立てる
    activity_data = build_activity_data(@activity)
    InboxDelivery.new(activity_data, @activity.actor).deliver_all(target_inboxes)

    @activity.update!(
      delivered: true,
      delivered_at: Time.current,
      delivery_attempts: @activity.delivery_attempts + 1
    )
  rescue StandardError => e
    Rails.logger.error "💥 SendActivityJob error for activity #{activity_id}: #{e.message}"
    @activity&.update(
      delivery_attempts: (@activity.delivery_attempts || 0) + 1,
      last_delivery_error: "#{e.class}: #{e.message}"
    )
    raise # Active Job のretry_onに委譲
  end

  private

  def build_activity_data(activity)
    ActivityBuilders.build(activity)
  end
end
