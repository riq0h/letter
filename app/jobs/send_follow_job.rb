# frozen_string_literal: true

# 他サーバの相手へのフォローの申し込み(Follow)を送る。成否の記録と送り直しは、ほかの配送と同じ(InboxDelivery)。
# ユーザが自分で始めた操作なので、配送を止めているサーバにも送る(Mastodonの bypass_availability と同じ)。
# 相手のサーバが応答しないあいだ、フォローは申し込み中のまま残る
class SendFollowJob < ApplicationJob
  include ActorRefreshOnRetry

  queue_as :default

  # 2つ目以降の引数(試行回数)は使わない。送り直しは RedeliverActivityJob が行う
  def perform(follow, *)
    target = follow.target_actor
    delivery = InboxDelivery.new(build_follow_activity(follow), follow.actor)
    result = deliver_following_moved_inbox(delivery, target, target.preferred_inbox, bypass_availability: true)

    if result[:success]
      # 送っただけでは成立しない。相手の承認(Accept)を待つ
      Rails.logger.info "✅ Follow activity sent successfully for follow #{follow.id}"
    elsif refused?(result)
      # 相手のサーバが受け取らないと答えた申し込みは、申し込み中のまま残さない。ロックが空かずに消せなかったら
      # ジョブごとやり直す(断られた申し込みには送り直しの予定が無いので、やり直しても配送は重ならない)
      Rails.logger.error "💥 Follow #{follow.id} was refused by the server of #{target.ap_id}; removing it"
      with_database_lock_retry { follow.destroy }
    else
      Rails.logger.warn "⏳ Follow #{follow.id} not delivered yet; it will be redelivered"
    end
  end

  private

  def build_follow_activity(follow)
    {
      '@context' => Rails.application.config.activitypub.context_url,
      'type' => 'Follow',
      'id' => follow.follow_activity_ap_id,
      'actor' => follow.actor.ap_id,
      'object' => follow.target_actor.ap_id,
      'published' => Time.current.iso8601
    }
  end
end
