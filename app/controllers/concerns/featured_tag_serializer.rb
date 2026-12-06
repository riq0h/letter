# frozen_string_literal: true

module FeaturedTagSerializer
  extend ActiveSupport::Concern

  private

  # MastodonのFeaturedTagと同じ形。statuses_count は文字列、last_status_at は日付だけ。
  # url は、このサーバのハッシュタグのページ(Mastodonはアカウントのタグ付き投稿の一覧のページ)
  def serialized_featured_tag(featured_tag)
    {
      id: featured_tag.id.to_s,
      name: featured_tag.name,
      url: "#{Rails.application.config.activitypub.base_url}/tags/#{ERB::Util.url_encode(featured_tag.name)}",
      statuses_count: featured_tag.statuses_count.to_s,
      last_status_at: featured_tag.last_status_at&.to_date&.iso8601
    }
  end
end
