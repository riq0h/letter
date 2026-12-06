# frozen_string_literal: true

class SendActivityJob < ApplicationJob
  include ActivityPubObjectBuilding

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
    case activity.activity_type
    when 'Create'
      if vote_activity?(activity)
        ActivityBuilders::VoteActivityBuilder.new(activity).build
      else
        ActivityBuilders::CreateActivityBuilder.new(activity).build
      end
    when 'Announce'
      ActivityBuilders::AnnounceActivityBuilder.new(activity).build
    when 'Update'
      build_update_activity_data(activity)
    when 'Delete'
      ActivityBuilders::DeleteActivityBuilder.new(activity).build
    when 'Undo'
      ActivityBuilders::UndoActivityBuilder.new(activity).build
    else
      ActivityBuilders::SimpleActivityBuilder.new(activity).build
    end
  end

  def build_update_activity_data(activity)
    unless activity.object
      Rails.logger.warn "⚠️ Update activity #{activity.id} has no object"
      return ActivityBuilders::SimpleActivityBuilder.new(activity).build
    end

    {
      '@context' => ActivityPubObjectSerializer::POST_CONTEXT,
      'id' => activity.ap_id,
      'type' => 'Update',
      'actor' => activity.actor.ap_id,
      'published' => activity.published_at.iso8601,
      'object' => activity.object.to_activitypub,
      'to' => build_activity_audience(activity.object, :to),
      'cc' => build_activity_audience(activity.object, :cc)
    }
  end

  # Voteアクティビティかどうかを判定
  def vote_activity?(activity)
    return false if activity.raw_data.blank?

    parsed = JSON.parse(activity.raw_data)
    parsed.key?('vote_choice')
  rescue JSON::ParserError
    false
  end
end
