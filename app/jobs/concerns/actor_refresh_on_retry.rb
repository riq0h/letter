# frozen_string_literal: true

# 1人の相手へ送る活動(フォロー・ブロックとその解除)で、宛先のinboxが受け取りを断ったときの扱い。
# 相手のアクターの文書を取り直し、inboxが移っていれば新しいinboxへ送る。
# 相手のサーバが応答しないときなどの送り直しは、ほかの配送と同じ(InboxDelivery)
module ActorRefreshOnRetry
  extend ActiveSupport::Concern

  private

  # inbox へ送り、InboxDelivery#deliver の結果を返す。断られたら(404・410など)アクターを取り直し、
  # 取り直す前には無かったinboxがあれば、そこへ1度だけ送ってその結果を返す
  def deliver_following_moved_inbox(delivery, actor, inbox, **)
    result = delivery.deliver(inbox, **)
    return result unless refused?(result)

    known_inboxes = [actor.preferred_inbox, actor.inbox_url, inbox]
    refresh_actor_data(actor)
    moved_inbox = ([actor.preferred_inbox, actor.inbox_url].compact_blank - known_inboxes).first
    return result unless moved_inbox

    Rails.logger.info "🔄 Delivering to the moved inbox of #{actor.ap_id}: #{moved_inbox}"
    delivery.deliver(moved_inbox, **)
  end

  # 相手のサーバが、受け取らないと答えたか(送り直しても変わらない)
  def refused?(result)
    result.present? && !result[:success] && !UnavailableServer.delivery_failure?(result)
  end

  # アクターの文書を取り直し、移ったinboxなどを記録に反映する
  def refresh_actor_data(actor)
    refreshed = ActorFetcher.new.refresh(actor)
    Rails.logger.info "✅ Actor data refreshed for #{actor.ap_id}" if refreshed
  rescue StandardError => e
    Rails.logger.warn "Failed to refresh actor data: #{e.message}"
  end
end
