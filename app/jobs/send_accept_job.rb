# frozen_string_literal: true

# 他サーバの相手からのフォローを承認したこと(Accept)を、相手のサーバに伝える。
# 配送を止めているサーバの扱い・成否の記録・送り直しは、ほかの配送と同じ(InboxDelivery)
class SendAcceptJob < ApplicationJob
  queue_as :default

  def perform(follow)
    activity_record = find_accept_activity(follow)
    signing_actor = follow.target_actor
    result = InboxDelivery.new(build_accept_activity(follow), signing_actor).deliver(follow.actor.inbox_url)
    return unless result

    # 届かなかった理由は、ActivitySenderがwarnで残している
    Rails.logger.info "✅ Accept for follow #{follow.id} #{result[:success] ? 'sent' : 'not delivered'}"
    record_delivery(follow, activity_record, result)
  end

  private

  def build_accept_activity(follow)
    {
      '@context' => Rails.application.config.activitypub.context_url,
      'type' => 'Accept',
      'id' => "#{follow.target_actor.ap_id}#accepts/follows/#{follow.id}",
      'actor' => follow.target_actor.ap_id,
      'object' => {
        'type' => 'Follow',
        'id' => follow.follow_activity_ap_id,
        'actor' => follow.actor.ap_id,
        'object' => follow.target_actor.ap_id
      }
    }
  end

  def find_accept_activity(follow)
    Activity.find_by(
      activity_type: 'Accept',
      actor: follow.target_actor,
      target_ap_id: follow.ap_id
    )
  end

  # 最初の配送の成否を、フォローとAcceptの活動の記録に残す。ロックの競合などで書けなくても、
  # ジョブをやり直して同じAcceptを送り直すことはしない(InboxDelivery#record と同じ)
  def record_delivery(follow, activity_record, result)
    with_database_lock_retry do
      follow.update!(accepted: true) if result[:success]
      update_activity_record(activity_record, result) if activity_record
    end
  rescue StandardError => e
    Rails.logger.warn "⚠️ Sent the Accept for follow #{follow.id} but could not record it: #{e.class}: #{e.message}"
  end

  def update_activity_record(activity_record, result)
    attempts = activity_record.delivery_attempts + 1
    if result[:success]
      activity_record.update!(delivered: true, delivered_at: Time.current, delivery_attempts: attempts)
    else
      activity_record.update!(delivery_attempts: attempts, last_delivery_error: result[:error] || 'HTTP request failed')
    end
  end
end
