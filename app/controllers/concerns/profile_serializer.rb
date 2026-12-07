# frozen_string_literal: true

# 自分のプロフィールを編集するための形(MastodonのREST::ProfileSerializerと同じ)。
# クライアントはこれを編集欄の初期値にして送り返すので、Accountと違い、表示名・自己紹介・補足情報は
# 入力したままの文字で返し、設定していないアバター・ヘッダーは既定の画像ではなくnullで返す
module ProfileSerializer
  extend ActiveSupport::Concern
  include AccountSerializer
  include FeaturedTagSerializer

  private

  def serialized_profile(account)
    avatar = BlobStorage.public_url(account.avatar)
    header = BlobStorage.public_url(account.header)

    {
      id: account.id.to_s,
      display_name: account.display_name.to_s,
      note: account.note.to_s,
      fields: account_source_fields(account),
      formatted_note: format_text_for_api(account.note || ''),
      formatted_fields: account_fields(account),
      avatar: avatar,
      avatar_static: avatar,
      avatar_description: account.avatar_description.to_s,
      header: header,
      header_static: header,
      header_description: account.header_description.to_s,
      locked: account.manually_approves_followers || false,
      bot: %w[Service Application].include?(account.actor_type),
      discoverable: account.discoverable || false,
      indexable: account.indexable || false,
      featured_tags: account.featured_tags.includes(:tag).recent.map { |featured_tag| serialized_featured_tag(featured_tag) }
    }.merge(unsupported_profile_settings)
  end

  # このサーバに設定の無い項目。フォロー・フォロワーの一覧は隠せず、プロフィールのメディア・おすすめのタブと
  # 記事の著者の表示(attribution_domains)は無いので、Mastodonの既定の値を返す
  def unsupported_profile_settings
    { hide_collections: false, show_media: true, show_media_replies: true, show_featured: true, attribution_domains: [] }
  end
end
