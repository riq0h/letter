# frozen_string_literal: true

# フォロワーへのActivityPub配信ロジックを共通化するconcern。
# 配送を止めているサーバの扱い・成否の記録・送り直し・並べて送ることは、SendActivityJob と同じ(InboxDelivery)
module ActivityDistribution
  extend ActiveSupport::Concern

  private

  # 宛先(inboxes)を指定しなければ、フォロワーのサーバへ配る
  def distribute_activity(activity, actor, inboxes: Actor.delivery_inboxes(actor.followers))
    InboxDelivery.new(activity, actor).deliver_all(inboxes)
  end
end
