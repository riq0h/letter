# frozen_string_literal: true

# ActivityPub配信ジョブ共通のリトライ時アクター更新ロジック
module ActorRefreshOnRetry
  extend ActiveSupport::Concern

  private

  def should_refresh_actor?(attempt)
    # 初回失敗時のみアクター情報を更新
    attempt == 1
  end

  # アクターの文書を取り直し、移ったinboxなどを記録に反映する
  def refresh_actor_data(actor)
    refreshed = ActorFetcher.new.refresh(actor)
    Rails.logger.info "✅ Actor data refreshed for #{actor.ap_id}" if refreshed
  rescue StandardError => e
    Rails.logger.warn "Failed to refresh actor data: #{e.message}"
  end
end
