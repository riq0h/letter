# frozen_string_literal: true

# 使い終わったOAuthの記録を消す(Mastodonの Vacuum::AccessTokensVacuum と同じ考え方)。
# 失効させたアクセストークンと、使用済み・期限切れの認可コードは、Doorkeeperが自動では消さない。
# 期限切れのアクセストークンは、リフレッシュトークンで更新できるので消さない
class OauthTokenCleanupJob < ApplicationJob
  queue_as :low_priority

  # 失効・発行からこの時間を過ぎたものを消す
  GRACE_PERIOD = 1.day

  def perform
    cutoff = GRACE_PERIOD.ago
    tokens = remove_revoked_tokens(cutoff)
    grants = remove_finished_grants(cutoff)

    Rails.logger.info "🧹 OAuth cleanup: #{tokens} revoked tokens, #{grants} used or expired grants removed" if (tokens + grants).positive?
  end

  private

  def remove_revoked_tokens(cutoff)
    revoked = Doorkeeper::AccessToken.where(revoked_at: ...cutoff)
    WebPushSubscription.where(access_token_id: revoked.select(:id)).delete_all
    revoked.delete_all
  end

  def remove_finished_grants(cutoff)
    Doorkeeper::AccessGrant.where(created_at: ...cutoff).find_each.count do |grant|
      (grant.revoked? || grant.expired?) && grant.delete
    end
  end
end
