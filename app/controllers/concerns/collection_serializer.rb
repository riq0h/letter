# frozen_string_literal: true

# コレクション(Mastodon 4.6の Collection。REST::CollectionSerializer と同じ形)。letterが持つのは、
# 他サーバの人のコレクションのうち、このサーバのアカウントが同意して載っているものだけ(Collection)。
# 項目(items)は、このサーバのアカウントの分(同意の記録)だけを返し、item_count はその数にする
# (Mastodonも、見る人に見せる項目の数を item_count にする)
module CollectionSerializer
  extend ActiveSupport::Concern

  private

  def serialized_collection(collection)
    items = collection.feature_authorizations.sort_by(&:id).map { |authorization| serialized_collection_item(authorization) }

    {
      id: collection.id.to_s,
      uri: collection.uri,
      name: collection.name,
      # 他サーバの説明はHTML。Mastodonと同じく、出すときに許可リストで無害化する
      description: collection.description_html.nil? ? nil : StrictHtmlSanitizer.sanitize(collection.description_html),
      language: collection.language,
      account_id: collection.account_id.to_s,
      local: false,
      sensitive: collection.sensitive,
      discoverable: collection.discoverable,
      url: collection.url,
      item_count: items.size,
      created_at: collection.created_at.iso8601,
      updated_at: collection.updated_at.iso8601,
      tag: serialized_collection_tag(collection.tag_name),
      items: items
    }
  end

  # 項目(Mastodonの CollectionItem)。同意した記録なので、いつも承認済み
  def serialized_collection_item(authorization)
    {
      id: authorization.id.to_s,
      state: 'accepted',
      created_at: authorization.created_at.iso8601,
      account_id: authorization.actor_id.to_s
    }
  end

  # 主題のハッシュタグ(Mastodonの ShallowTag)。URLはこのサーバのタグのページ
  def serialized_collection_tag(name)
    return if name.blank?

    { name: name, url: "#{Rails.application.config.activitypub.base_url}/tags/#{ERB::Util.url_encode(Tag.normalize(name))}" }
  end
end
