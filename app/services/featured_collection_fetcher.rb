# frozen_string_literal: true

# 他サーバのアカウントのピン留め(featured コレクション)を取得し、こちらの記録をその内容に合わせる。
# Mastodon の FetchFeaturedCollectionService と同じく、アカウントと同じホストにある本人の投稿だけを
# ピン留めとして受け入れる。他人の投稿まで受け入れると、その作者のアクターを作り、そのアクターの
# ピン留めをまた取りに行く、という取り込みが際限なく続くため
class FeaturedCollectionFetcher
  # プロフィールを開いたときに取り直す間隔。ピン留めが無いときも、この間は取り直さない
  # (開くたびに相手のサーバへ取りに行かないため)
  REFRESH_INTERVAL = 1.day
  # コレクションを取得できなかったときは、この間をおいて取り直す
  RETRY_INTERVAL = 1.hour
  # 1つのアカウントについて取り込むピン留めの数(項目ごとに投稿を取りに行くことがあるので、数を抑える)
  MAX_ITEMS = 5
  COLLECTION_TYPES = %w[Collection OrderedCollection CollectionPage OrderedCollectionPage].freeze

  def initialize
    @resolver = Search::RemoteResolverService.new
  end

  # 前回の取得から間が空いていれば、ジョブで取り直す
  def sync_later_if_stale(actor)
    return nil unless claim_refresh(actor)

    UpdatePinPostsJob.perform_later(actor.id)
  end

  # featured コレクションを取得し、ピン留めの記録をその内容に合わせて、ピン留めの投稿を返す。
  # コレクションを取得できなければ nil を返し、記録は変えない(一時的な失敗で、続いているピン留めを消さないため)。
  # 取得できれば、外れた投稿の記録を消して新しい投稿の記録を作り、続いている投稿の記録はそのまま残す。
  # 有効な項目が無ければ [] を返し、記録はすべて消える
  def sync(actor)
    return nil if actor.local? || actor.featured_url.blank?

    # 取得を始める前に記録し、同じアカウントを同時に開いたときに重ねて取りに行かないようにする
    record_fetch(actor, expires_in: REFRESH_INTERVAL)
    objects = fetch_and_replace(actor)
    # 取得できなかったときは、間を短くして取り直せるようにする
    record_fetch(actor, expires_in: RETRY_INTERVAL) if objects.nil?
    objects
  end

  # uri の投稿が actor のピン留めとして受け入れられるなら、その投稿を返す(受信した Add でも使う)。
  # アクターと別ホストの URI は取りに行かない。まだ無い投稿は、作者が actor 本人だと確かめてから保存する
  def resolve_pinned_status(actor, uri)
    return nil unless ActivityPubOrigin.same_host?(uri, actor.ap_id)

    object = ActivityPubObject.find_by(ap_id: uri) ||
             @resolver.resolve_remote_status_for_pinned(uri, expected_actor_uri: actor.ap_id)
    # Mastodon と同じく、本人の投稿で、DM でないものだけ
    object if object && object.actor_id == actor.id && !object.direct?
  end

  # 受信した Add のピン留めを1件加える(Mastodon の ActivityPub::Activity::Add と同じ)。
  # まだ無い投稿はここで取りに行くので、手元に無い投稿ではジョブ(FetchPinnedStatusJob)から呼ぶ
  def add_pin(actor, uri)
    object = resolve_pinned_status(actor, uri)
    return if object.nil? || PinnedStatus.exists?(actor: actor, object: object)

    PinnedStatus.create!(actor: actor, object: object, position: PinnedStatus.next_position_for(actor))
    Rails.logger.info "📌 Pinned status added: #{actor.username}@#{actor.domain} pinned #{object.ap_id}"
  rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid
    # 同じピン留めが同時に記録された
    nil
  end

  private

  def fetched_cache_key(actor)
    "featured_collection:fetched:#{actor.id}"
  end

  # 前回の取得から間が空いていれば、取り直す番を取る。記録が無い(期限切れの)ときだけ書けるので、
  # 同じアカウントを同時に開いても、取りに行くのは1つだけになる
  def claim_refresh(actor)
    return false if actor.local? || actor.featured_url.blank?

    Rails.cache.write(fetched_cache_key(actor), Time.current, expires_in: REFRESH_INTERVAL, unless_exist: true)
  end

  def record_fetch(actor, expires_in:)
    Rails.cache.write(fetched_cache_key(actor), Time.current, expires_in: expires_in)
  end

  def fetch_and_replace(actor)
    item_uris = fetch_item_uris(actor)
    return nil if item_uris.nil?

    objects = item_uris.filter_map { |uri| resolve_pinned_status(actor, uri) }.uniq
    replace_pins(actor, objects)
    Rails.logger.info "📌 Synced #{objects.size} featured items for #{actor.username}@#{actor.domain}"
    objects
  rescue StandardError => e
    Rails.logger.error "❌ Failed to sync featured collection for #{actor.username}@#{actor.domain}: #{e.class}: #{e.message}"
    nil
  end

  # 項目の URI のうち、アクターと同じホストのものを先頭から MAX_ITEMS 件。コレクションを取得できなければ nil
  def fetch_item_uris(actor)
    collection = fetch_collection(actor, actor.featured_url)
    # ページに分かれていれば、Mastodon と同じく最初のページだけを見る(next はたどらない)
    collection = fetch_collection(actor, collection['first']) if collection && collection['first'].present?
    return nil unless collection && COLLECTION_TYPES.include?(collection['type'])

    Array.wrap(collection['orderedItems'] || collection['items'])
         .filter_map { |item| ActivityPubOrigin.value_or_id(item) }
         .select { |uri| ActivityPubOrigin.same_host?(uri, actor.ap_id) }
         .uniq
         .first(MAX_ITEMS)
  end

  # 埋め込まれたコレクションはそのまま使い、URL ならアクターと同じホストのものだけを取得する
  def fetch_collection(actor, collection_or_uri)
    return collection_or_uri if collection_or_uri.is_a?(Hash)
    return nil unless ActivityPubOrigin.same_host?(collection_or_uri, actor.ap_id)

    data = ActivityPubHttpClient.fetch_object(collection_or_uri)
    data if data.is_a?(Hash)
  end

  # コレクションの並び(先頭が最も前)を position に写す。表示は position の大きい順なので、先頭ほど大きくする
  def replace_pins(actor, objects)
    actor.pinned_statuses.where.not(object_id: objects.map(&:id)).delete_all

    pins = actor.pinned_statuses.index_by(&:object_id)
    objects.each_with_index do |object, index|
      position = objects.size - 1 - index
      pin = pins[object.id]
      if pin
        pin.update_column(:position, position) unless pin.position == position
      else
        PinnedStatus.create!(actor: actor, object: object, position: position)
      end
    rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid
      # 同じアカウントを同時に取り直し、先に記録が作られていた
      nil
    end
  end
end
