# frozen_string_literal: true

# フォロワーへのActivityPub配信ロジックを共通化するconcern。
# 相手の一時的な不調で届かなかった宛先は、RedeliverActivityJobで送り直す
module ActivityDistribution
  extend ActiveSupport::Concern

  private

  # 宛先(inboxes)を指定しなければ、フォロワーのサーバへ配る
  def distribute_activity(activity, actor, inboxes: Actor.delivery_inboxes(actor.followers))
    inboxes.each do |inbox_url|
      send_activity_to_inbox(activity, inbox_url, actor)
    end
  end

  def send_activity_to_inbox(activity, inbox_url, actor)
    activity_sender = ActivitySender.new

    result = activity_sender.send_activity(
      activity: activity,
      target_inbox: inbox_url,
      signing_actor: actor
    )
    RedeliverActivityJob.schedule(activity, inbox_url, actor) if UnavailableServer.delivery_failure?(result)

    result[:success]
  rescue StandardError => e
    Rails.logger.error "💥 Error sending #{activity['type']} activity to #{inbox_url}: #{e.message}"
    false
  end
end
