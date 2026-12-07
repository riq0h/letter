# frozen_string_literal: true

# 他サーバの相手をブロックしたこと(Block)を、相手のサーバに伝える。
# 配送を止めているサーバの扱い・成否の記録・送り直しは、ほかの配送と同じ(InboxDelivery)
class SendBlockJob < ApplicationJob
  include ActorRefreshOnRetry

  queue_as :default

  # 2つ目以降の引数(試行回数)は使わない。送り直しは RedeliverActivityJob が行う
  def perform(block, *)
    target = block.target_actor
    delivery = InboxDelivery.new(build_block_activity(block), block.actor)
    result = deliver_following_moved_inbox(delivery, target, target.preferred_inbox)
    return unless result

    # 届かなかった理由は、ActivitySenderがwarnで残している
    Rails.logger.info "🚫 Block #{block.id} #{result[:success] ? 'sent' : 'not delivered'} to #{target.ap_id}"
  end

  private

  def build_block_activity(block)
    {
      '@context' => Rails.application.config.activitypub.context_url,
      'type' => 'Block',
      'id' => block.ap_id,
      'actor' => block.actor.ap_id,
      'object' => block.target_actor.ap_id,
      'published' => Time.current.iso8601
    }
  end
end
