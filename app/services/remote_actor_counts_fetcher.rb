# frozen_string_literal: true

# 他サーバのアカウントの投稿数・フォロー数・フォロワー数を、相手のサーバにある outbox・following・
# followers の各コレクションの totalItems から読んで保存する(Mastodon の
# ActivityPub::ProcessAccountService#collection_info と同じ)。
# こちらには相手の投稿やフォロー関係の一部しか無いので、こちらの記録を数えても正しい数にならない。
# コレクションを取得できないときや totalItems が無いとき(数を隠しているサーバ)は、その数を変えない
class RemoteActorCountsFetcher
  # プロフィールを開いたときに取り直す間隔(開くたびに相手のサーバへ取りに行かないため)
  REFRESH_INTERVAL = 1.day
  # コレクションを1つも取得できなかったとき(相手のサーバが落ちているなど)に、次に取り直すまでの間隔
  RETRY_INTERVAL = 1.hour
  # 保存できる数の上限(これを超える totalItems は信用せず、数を変えない)
  MAX_COUNT = (2**31) - 1
  # 数の列と、その数を持つコレクションのURLの列
  COLLECTIONS = { posts_count: :outbox_url, following_count: :following_url, followers_count: :followers_url }.freeze

  # アカウントを登録・更新したときに、ジョブで取り直す。ジョブを積めなくても、呼び出し元の処理は止めない
  def self.sync_later(actor)
    FetchRemoteActorCountsJob.perform_later(actor.id) if actor && !actor.local?
  rescue StandardError => e
    Rails.logger.error "Failed to enqueue counts fetch for actor #{actor.id}: #{e.message}"
  end

  # 前回の取得から間が空いていれば、ジョブで取り直す。ジョブを積めなくても、呼び出し元の処理は止めない
  def sync_later_if_stale(actor)
    return nil unless syncable?(actor)
    return nil unless Rails.cache.write(fetched_cache_key(actor), Time.current, expires_in: REFRESH_INTERVAL, unless_exist: true)

    enqueue_or_forget(actor)
  end

  # 各コレクションを取得し、読めた数だけを保存する。保存した数を返す
  def sync(actor)
    return {} unless syncable?(actor)

    collections = COLLECTIONS.transform_values { |url_column| fetch_collection(actor.public_send(url_column)) }
    record_fetch(actor, expires_in: collections.values.any? ? REFRESH_INTERVAL : RETRY_INTERVAL)
    counts = collections.transform_values { |collection| total_items(collection) }.compact
    # 数だけを書き換える(updated_at を動かすと、アカウントを含む表示のキャッシュが作り直しになる)
    actor.update_columns(counts) if counts.any?
    counts
  end

  private

  def syncable?(actor)
    actor.present? && !actor.local?
  end

  def fetched_cache_key(actor)
    "remote_actor_counts:fetched:#{actor.id}"
  end

  def record_fetch(actor, expires_in:)
    Rails.cache.write(fetched_cache_key(actor), Time.current, expires_in: expires_in)
  end

  # 積めなかったときは取得の記録を消し、次に開いたときにもう一度積めるようにする
  def enqueue_or_forget(actor)
    FetchRemoteActorCountsJob.perform_later(actor.id)
  rescue StandardError => e
    Rails.logger.error "Failed to enqueue counts fetch for actor #{actor.id}: #{e.message}"
    Rails.cache.delete(fetched_cache_key(actor))
    nil
  end

  def fetch_collection(collection_url)
    return nil unless collection_url.is_a?(String) && collection_url.match?(/\Ahttps?:\/\//i)

    collection = ActivityPubHttpClient.fetch_object(collection_url)
    collection if collection.is_a?(Hash)
  end

  def total_items(collection)
    total = collection['totalItems'] if collection
    total.to_i if total.is_a?(Numeric) && total.between?(0, MAX_COUNT)
  end
end
