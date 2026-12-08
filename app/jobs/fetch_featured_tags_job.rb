# frozen_string_literal: true

# 他サーバのアカウントの注目のハッシュタグ(featuredTags のコレクション)を取り直す
# (MastodonのActivityPub::SynchronizeFeaturedTagsCollectionWorkerと同じ)。
# アカウントの文書を受け取るたびに積むが、まだ動いていないジョブがあれば重ねて積まない
class FetchFeaturedTagsJob < ApplicationJob
  # 積んだジョブが動かなかったときに、次の取り直しを止め続けないよう、まだ動いていないことの印はこの時間で消す
  PENDING_MARK_TTL = 10.minutes

  queue_as :pull

  def self.enqueue_for(actor, collection_or_uri)
    return if collection_or_uri.blank? || actor.local?
    return unless mark_pending(actor.id)

    perform_later(actor.id, collection_or_uri)
  end

  # 印を書けたとき(まだ積まれていないとき)に true。キャッシュが使えないときは、まとめずに積む
  def self.mark_pending(actor_id)
    Rails.cache.write(pending_key(actor_id), true, expires_in: PENDING_MARK_TTL, unless_exist: true)
  rescue StandardError
    true
  end

  def self.pending_key(actor_id)
    "featured_tags_fetch_pending:#{actor_id}"
  end

  def perform(actor_id, collection_or_uri)
    Rails.cache.delete(self.class.pending_key(actor_id))

    actor = Actor.find_by(id: actor_id, local: false)
    return unless actor

    count = FeaturedTagsCollectionFetcher.new.sync(actor, collection_or_uri)
    Rails.logger.info "🏷️ Synced #{count} featured tags for #{actor.acct}" if count
  end
end
