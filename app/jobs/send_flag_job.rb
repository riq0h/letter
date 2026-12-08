# frozen_string_literal: true

# 他サーバのアカウントへの通報(Flag)を、そのアカウントのサーバへ送る。
# 宛先は共有のinboxではなく相手のアカウントのinbox(MastodonのReportService#forward_to_origin! と同じ)。
# そのinboxに断られたら、ブロックなどと同じくアクターを取り直し、移った先(共有のinboxのこともある)へ
# 1度だけ送り直す。Mastodonは届いたinboxに関係なくFlagを扱うので、共有のinboxへ届いても同じ。
# 成否の記録と送り直しは、ほかの配送と同じ(InboxDelivery)
class SendFlagJob < ApplicationJob
  include ActorRefreshOnRetry

  queue_as :default

  # @param flag [Hash] 組み立て済みのFlag
  # @param actor_id [Integer] 署名する、このサーバのアカウント
  # @param target_actor_id [Integer] 通報した相手
  def perform(flag, actor_id, target_actor_id)
    actor = Actor.find_by(id: actor_id, local: true)
    target = Actor.find_by(id: target_actor_id, local: false)
    return unless actor && target

    delivery = InboxDelivery.new(flag, actor)
    result = deliver_following_moved_inbox(delivery, target, target.inbox_url)
    return unless result

    # 届かなかった理由は、ActivitySenderがwarnで残している
    Rails.logger.info "🚩 Flag #{flag['id']} #{result[:success] ? 'sent' : 'not delivered'} to #{target.ap_id}"
  end
end
