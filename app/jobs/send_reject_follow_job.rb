# frozen_string_literal: true

# 他サーバの相手からのフォロー(またはフォローリクエスト)を断ったことを、相手のサーバに伝える。
# 相手のサーバはこれを受けて、相手側のフォローを外す。フォローの記録は先に消してよいよう、
# 送るのに要る値だけを受け取る。配送を止めているサーバの扱い・成否の記録・送り直しは、ほかの配送と同じ(InboxDelivery)
class SendRejectFollowJob < ApplicationJob
  queue_as :default

  def perform(local_actor_id, follower_id, follow_activity_ap_id)
    local_actor = Actor.find_by(id: local_actor_id)
    follower = Actor.find_by(id: follower_id)
    return unless local_actor&.local? && follower && !follower.local?

    reject = payload(local_actor, follower, follow_activity_ap_id)
    result = InboxDelivery.new(reject, local_actor).deliver(follower.inbox_url)
    return unless result

    # 届かなかった理由は、ActivitySenderがwarnで残している
    Rails.logger.info "🚫 Reject Follow #{result[:success] ? 'sent' : 'not delivered'} to #{follower.ap_id}"
  end

  private

  def payload(local_actor, follower, follow_activity_ap_id)
    {
      '@context' => Rails.application.config.activitypub.context_url,
      'id' => "#{local_actor.ap_id}#rejects/follows/#{SecureRandom.hex(8)}",
      'type' => 'Reject',
      'actor' => local_actor.ap_id,
      'object' => {
        'id' => follow_activity_ap_id,
        'type' => 'Follow',
        'actor' => follower.ap_id,
        'object' => local_actor.ap_id
      }
    }
  end
end
