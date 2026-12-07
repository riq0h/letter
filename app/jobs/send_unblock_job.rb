# frozen_string_literal: true

# 他サーバの相手のブロックを解除したこと(Undo Block)を、相手のサーバに伝える。
# 配送を止めているサーバの扱い・成否の記録・送り直しは、ほかの配送と同じ(InboxDelivery)
class SendUnblockJob < ApplicationJob
  include ActorRefreshOnRetry

  queue_as :default

  # block_ap_idは送ったBlockのid。受け取る側が元のBlockと突き合わせられるよう、Undoに同じidで埋め込む。
  # 4つ目の引数(試行回数)は使わない。送り直しは RedeliverActivityJob が行う
  def perform(actor_ap_id, target_actor_ap_id, target_inbox_url, _attempt = 1, block_ap_id: nil)
    @block_ap_id = block_ap_id
    actor = Actor.find_by(ap_id: actor_ap_id)
    target_actor = Actor.find_by(ap_id: target_actor_ap_id)

    return unless actor&.local? && target_actor

    delivery = InboxDelivery.new(build_unblock_activity(actor, target_actor), actor)
    result = deliver_following_moved_inbox(delivery, target_actor, target_inbox_url)
    return unless result

    # 届かなかった理由は、ActivitySenderがwarnで残している
    Rails.logger.info "🔓 Undo Block #{result[:success] ? 'sent' : 'not delivered'} to #{target_actor.ap_id}"
  end

  private

  def build_unblock_activity(actor, target_actor)
    {
      '@context' => Rails.application.config.activitypub.context_url,
      'type' => 'Undo',
      'id' => ApIdGeneration.generate_ap_id,
      'actor' => actor.ap_id,
      'object' => {
        'type' => 'Block',
        'id' => @block_ap_id || ApIdGeneration.generate_ap_id,
        'actor' => actor.ap_id,
        'object' => target_actor.ap_id
      },
      'published' => Time.current.iso8601
    }
  end
end
