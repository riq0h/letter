# frozen_string_literal: true

# 検索エンジン向けの構造化データ(schema.org のJSON-LD)。プロフィールのページを ProfilePage・Person、
# 投稿のページを SocialMediaPosting として出す。型と項目は Mastodon の SEO::ProfilePageSerializer・
# SEO::PersonSerializer・SEO::SocialMediaPostingSerializer と同じ。
#
# Mastodonと違うところ:
# - 注意書き(CW)のある投稿は、本文(text)・添付・リンク先(sharedContent)を出さない
# - 閲覧注意の投稿は、添付を出さない(OGPの画像に使わないのと同じ)
# - 引用元・返信先のURLは、訪問者が開ける投稿(公開・未収載)のものだけを出す
# - 動画・音声の embedUrl は出さない(添付だけを再生するページが無い)
module StructuredDataHelper
  SCHEMA_ORG_CONTEXT = 'https://schema.org'
  # 添付の種類と、構造化データの項目・型
  STRUCTURED_DATA_MEDIA_TYPES = { image: 'ImageObject', video: 'VideoObject', audio: 'AudioObject' }.freeze

  # プロフィールのページの <script type="application/ld+json">
  def profile_structured_data_tag(actor)
    structured_data_tag(
      '@context' => SCHEMA_ORG_CONTEXT,
      '@type' => 'ProfilePage',
      'datePublished' => actor.created_at.iso8601,
      'dateModified' => actor.updated_at.iso8601,
      'mainEntity' => structured_data_person(actor)
    )
  end

  # 投稿のページの <script type="application/ld+json">。訪問者が開けない投稿(フォロワー限定・DM)では何も出さない
  def post_structured_data_tag(post)
    return unless post.publicly_accessible?

    structured_data_tag(structured_data_posting(post))
  end

  private

  # 実行されないデータなので、CSPのnonceは要らない。本文に </script> などがあっても閉じないように、
  # <・>・& をJSONの \u 表記にして出す
  def structured_data_tag(data)
    tag.script(json_escape(data.to_json).html_safe, type: 'application/ld+json')
  end

  def structured_data_posting(post)
    {
      '@context' => SCHEMA_ORG_CONTEXT,
      '@type' => 'SocialMediaPosting',
      'url' => structured_data_post_url(post),
      'datePublished' => post.published_at.iso8601,
      'dateModified' => post.edited_at&.iso8601,
      **structured_data_text(post),
      'interactionStatistic' => [
        structured_data_counter('LikeAction', post.favourites_count),
        structured_data_counter('ShareAction', post.reblogs_count),
        structured_data_counter('ReplyAction', post.replies_count)
      ],
      **structured_data_media(post),
      **structured_data_related_posts(post),
      'author' => structured_data_person(post.actor)
    }
  end

  def structured_data_text(post)
    post.summary.present? ? {} : { 'text' => post.content.to_s }
  end

  # 引用元・リンク先(sharedContent)と返信先(parentItem)。あるものだけを返す
  def structured_data_related_posts(post)
    { 'sharedContent' => structured_data_shared_content(post), 'parentItem' => structured_data_parent_item(post) }.compact
  end

  def structured_data_person(actor)
    handle = "#{actor.username}@#{Rails.application.config.activitypub.domain}"
    {
      '@type' => 'Person',
      'name' => actor.display_name.presence || actor.username,
      'alternateName' => handle,
      'identifier' => handle,
      'interactionStatistic' => [structured_data_counter('FollowAction', actor.followers_count)],
      'agentInteractionStatistic' => [
        structured_data_counter('WriteAction', actor.posts_count),
        structured_data_counter('FollowAction', actor.following_count)
      ],
      'description' => actor.note,
      'image' => actor.avatar_url,
      'url' => structured_data_absolute_url(profile_path(actor.username))
    }
  end

  def structured_data_counter(action, count)
    { '@type' => 'InteractionCounter', 'interactionType' => "https://schema.org/#{action}", 'userInteractionCount' => count.to_i }
  end

  # 添付を種類ごとに分けたもの。注意書きのある投稿と閲覧注意の投稿では出さない。
  # 画像・動画・音声のどれでもない添付(文書など)は出さない
  def structured_data_media(post)
    return {} if post.sensitive? || post.summary.present?

    attachments = post.ordered_media_attachments
    STRUCTURED_DATA_MEDIA_TYPES.keys.each_with_object({}) do |kind, result|
      objects = attachments.select(&:"#{kind}?").map { |media| structured_data_media_object(media, kind) }
      result[kind.to_s] = objects if objects.any?
    end
  end

  def structured_data_media_object(media, kind)
    return structured_data_image_object(media) if kind == :image

    # サムネイルを作るのは動画だけ。無ければ thumbnailUrl を出さない
    thumbnail = media.preview_url if kind == :video
    {
      '@type' => STRUCTURED_DATA_MEDIA_TYPES[kind],
      'uploadDate' => media.created_at.iso8601,
      'contentUrl' => media.url,
      'thumbnailUrl' => thumbnail,
      'name' => media.description
    }.reject { |key, value| key == 'thumbnailUrl' && value.nil? }
  end

  # 画像は縮小版を持たないので、thumbnailUrl も元の画像を指す
  def structured_data_image_object(media)
    {
      '@type' => 'ImageObject',
      'contentUrl' => media.url,
      'thumbnailUrl' => media.url,
      'description' => media.description,
      'width' => media.width,
      'height' => media.height
    }
  end

  # 引用した投稿は引用元を、そうでなければ、ページに出すリンクプレビューのリンク先を指す。
  # 注意書きのある投稿では出さない
  def structured_data_shared_content(post)
    return if post.summary.present?

    if post.quoted?
      quoted = post.quote_posts.first&.quoted_object
      url = structured_data_post_url(quoted) if quoted&.publicly_accessible?
      { '@type' => 'SocialMediaPosting', 'url' => url } if url
    else
      preview = link_preview_for_display(extract_urls_from_content(post.content).first)
      { '@type' => 'WebPage', 'url' => preview.url } if preview&.title.present?
    end
  end

  # 返信先の投稿。ページの返信先の行がリンクにするものだけを出す(訪問者が開けない投稿は出さない)
  def structured_data_parent_item(post)
    url = reply_context_for(post)&.dig(:url)
    { '@type' => 'SocialMediaPosting', 'url' => structured_data_absolute_url(url) } if url
  end

  # 投稿のページのURL。このサーバの投稿は /@名前/ID、他サーバの投稿は相手のページ(http(s)のものだけ)
  def structured_data_post_url(post)
    url = quoted_post_url(post)
    structured_data_absolute_url(url) unless url == '#'
  end

  def structured_data_absolute_url(url)
    url.start_with?('/') ? "#{Rails.application.config.activitypub.base_url}#{url}" : url
  end
end
