# frozen_string_literal: true

require 'digest'

# 他サーバから届いた投稿の削除(Delete)を、しばらく覚えておく(MastodonのActivityPub::Activity#delete_later!と同じ)。
# 送り直しを待っていたCreate(こちらの一時的な失敗のあとなど)が削除より後に届いても、消された投稿を取り込まない。
# 送り主(作者)ごとに覚えるので、別のアカウントの削除で投稿が取り込まれなくなることは無い
module DeleteArrivedFirst
  # Mastodonは6時間。方針どおり約2倍
  EXPIRES_IN = 12.hours

  module_function

  def record!(actor, uri)
    return if actor.nil? || !uri.is_a?(String) || uri.blank?

    Rails.cache.write(cache_key(actor, uri), true, expires_in: EXPIRES_IN)
  rescue StandardError => e
    Rails.logger.warn "⚠️ Failed to remember the deletion of #{uri}: #{e.message}"
  end

  # actor が uri の投稿を削除したと、最近届いていたか
  def recorded?(actor, uri)
    return false if actor.nil? || !uri.is_a?(String) || uri.blank?
    return false unless Rails.cache.exist?(cache_key(actor, uri))

    Rails.logger.info "🗑️ Ignored #{uri}: its Delete arrived first"
    true
  rescue StandardError
    false
  end

  def cache_key(actor, uri)
    "delete_upon_arrival:#{actor.id}:#{Digest::SHA256.hexdigest(uri)}"
  end
end
