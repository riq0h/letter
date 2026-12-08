# frozen_string_literal: true

# 他サーバのアカウントの注目のハッシュタグ(アクターの featuredTags のコレクション)を取得し、こちらの記録
# (FeaturedTag)をその内容に合わせる(MastodonのActivityPub::FetchFeaturedTagsCollectionServiceと同じ)。
# 受信した Add・Remove の Hashtag(target が featured)も、ここで記録に足す・外す。
# 1つのアカウントについて記録するのは FeaturedTag::LIMIT 個まで。コレクションのページも、たどるのは
# FeaturedTag::LIMIT ページまで(Mastodonと同じ考え方)
class FeaturedTagsCollectionFetcher
  COLLECTION_TYPES = FeaturedCollectionFetcher::COLLECTION_TYPES

  # コレクションを取得し、記録を合わせて、注目タグの数を返す。取得できなければ nil を返し、記録は変えない
  # (一時的な失敗で、続いている注目タグを消さないため)
  def sync(actor, collection_or_uri)
    return nil if actor.local? || actor.suspended?

    names = fetch_names(actor, collection_or_uri)
    return nil if names.nil?

    tags = names.filter_map { |name| Tag.find_or_create_by_display_name(name) }.uniq.first(FeaturedTag::LIMIT)
    actor.featured_tags.where.not(tag_id: tags.map(&:id)).delete_all
    tags.each { |tag| feature(actor, tag) }
    tags.size
  end

  # 受信した Add の Hashtag。上限に達していれば足さない
  def add(actor, hashtag)
    name = hashtag_name(hashtag)
    tag = name && Tag.find_or_create_by_display_name(name)
    return if tag.nil? || actor.featured_tags.exists?(tag: tag)
    return if actor.featured_tags.count >= FeaturedTag::LIMIT

    feature(actor, tag)
  end

  # 受信した Remove の Hashtag
  def remove(actor, hashtag)
    name = hashtag_name(hashtag)
    tag = name && Tag.find_normalized(name)
    actor.featured_tags.where(tag: tag).delete_all if tag
  end

  private

  def feature(actor, tag)
    return if actor.featured_tags.exists?(tag: tag)

    actor.featured_tags.create!(tag: tag).reset_data!
  rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid
    # 同じアカウントを同時に取り直し、先に記録が作られていた
    nil
  end

  # Hashtag の name から先頭の # を外したもの。Hashtag でなければ nil
  def hashtag_name(item)
    return nil unless item.is_a?(Hash) && item['type'] == 'Hashtag' && item['name'].is_a?(String)

    item['name'].delete_prefix('#').presence
  end

  # 項目の Hashtag の名前(先頭から FeaturedTag::LIMIT 個)。コレクションを取得できなければ nil
  def fetch_names(actor, collection_or_uri)
    collection = fetch_collection(actor, collection_or_uri)
    collection = fetch_collection(actor, collection['first']) if collection && collection['first'].present?
    return nil unless collection

    names = []
    FeaturedTag::LIMIT.times do
      names.concat(page_items(collection).filter_map { |item| hashtag_name(item) })
      break if names.size >= FeaturedTag::LIMIT || collection['next'].blank?

      collection = fetch_collection(actor, collection['next'])
      break unless collection
    end
    names.uniq.first(FeaturedTag::LIMIT)
  end

  def page_items(collection)
    Array.wrap(collection['orderedItems'] || collection['items'])
  end

  # 埋め込まれたコレクションはそのまま使い、URL ならアカウントと同じホストのものだけを取得する
  # (MastodonのFetchFeaturedTagsCollectionServiceが reference_uri で確かめるのと同じ)
  def fetch_collection(actor, collection_or_uri)
    data = collection_or_uri
    unless data.is_a?(Hash)
      return nil unless ActivityPubOrigin.same_host?(collection_or_uri, actor.ap_id)

      data = ActivityPubHttpClient.fetch_object(collection_or_uri)
    end
    data if data.is_a?(Hash) && COLLECTION_TYPES.include?(data['type'])
  end
end
