# frozen_string_literal: true

class ActivityPubObjectSerializer
  include TextLinkingHelper

  id_ref = ->(id) { { '@id' => id, '@type' => '@id' } }
  # 投稿の文書で使う語をすべて定義したcontext。Mastodonと同じく、AS2の後に辞書を1つ置く。
  # 辞書は、どのアクティビティにも使う語(設定のcontext_url)に、投稿で使う語を足したもの
  # (atomUri・会話・投票・焦点・FEP-044fの引用・GoToSocialの引用の方針)。
  # JSON-LDとして読む実装は、定義の無い語(sensitiveやEmojiなど)を捨てるため
  POST_CONTEXT = [
    'https://www.w3.org/ns/activitystreams',
    Rails.application.config.activitypub.context_url.grep(Hash).reduce({}, :merge).merge(
      'ostatus' => 'http://ostatus.org#',
      'atomUri' => 'ostatus:atomUri',
      'inReplyToAtomUri' => 'ostatus:inReplyToAtomUri',
      'conversation' => 'ostatus:conversation',
      'votersCount' => 'toot:votersCount',
      'focalPoint' => { '@container' => '@list', '@id' => 'toot:focalPoint' },
      'quote' => id_ref.call('https://w3id.org/fep/044f#quote'),
      'quoteAuthorization' => id_ref.call('https://w3id.org/fep/044f#quoteAuthorization'),
      'gts' => 'https://gotosocial.org/ns#',
      'interactionPolicy' => id_ref.call('gts:interactionPolicy'),
      'canQuote' => id_ref.call('gts:canQuote'),
      'automaticApproval' => id_ref.call('gts:automaticApproval')
    )
  ].freeze

  def initialize(object)
    @object = object
  end

  def to_activitypub
    data = base_activitypub_data.merge(extended_activitypub_data)
    data = clean_null_values(data)

    data = add_poll_data(data) if @object.poll.present?
    add_post_context(data)
  end

  private

  attr_reader :object

  delegate :actor, :poll, to: :object

  def base_activitypub_data
    content = build_activitypub_content
    {
      'id' => object.ap_id,
      'type' => object.object_type,
      'attributedTo' => actor.ap_id,
      'content' => content,
      'published' => object.published_at.iso8601,
      'url' => object.public_url
    }.tap do |data|
      # 言語は contentMap で伝える(Mastodonと同じく、言語があるときだけ。値は content と同じもの)
      data['contentMap'] = { object.language => content } if object.language.present?
      data['updated'] = object.edited_at.iso8601 if object.edited?
    end
  end

  def extended_activitypub_data
    {
      'inReplyTo' => object.in_reply_to_ap_id,
      'to' => build_audience_list(:to),
      'cc' => build_audience_list(:cc),
      'attachment' => build_attachment_list,
      'tag' => build_tag_list,
      'summary' => object.summary,
      'sensitive' => object.sensitive?,
      'atomUri' => object.ap_id,
      'conversation' => conversation_uri,
      # FEP-7888: 解決可能な会話context(他サーバのスレッドバックフィルを可能にする)
      'context' => object.fep7888_context_uri,
      'likes' => likes_collection_data,
      'shares' => shares_collection_data,
      'source' => source_data,
      'replies' => replies_collection_data,
      'interactionPolicy' => build_interaction_policy
    }.tap do |data|
      add_quote_data(data) if object.quoted?
    end
  end

  def clean_null_values(data)
    data['inReplyTo'] = data['inReplyTo'] || nil
    data['summary'] = data['summary'] || nil
    data.reject { |k, v| v.nil? && %w[inReplyTo summary].exclude?(k) }
  end

  def add_poll_data(data)
    data['type'] = 'Question'
    data['endTime'] = poll.expires_at.iso8601 if poll.expires_at
    data['closed'] = poll.expires_at.iso8601 if poll.expires_at && poll.expired?
    data['votersCount'] = poll.voters_count || 0

    if poll.multiple
      data['anyOf'] = build_poll_options
    else
      data['oneOf'] = build_poll_options
    end

    data
  end

  def build_poll_options
    return [] unless poll.present? && poll.options.present?

    poll.options.map.with_index do |option, index|
      {
        'type' => 'Note',
        'name' => option['title'],
        # 集計を隠す投票は、締め切るまで票数を出さない(Mastodonと同じくnull)
        'replies' => {
          'type' => 'Collection',
          'totalItems' => (poll.option_votes_count(index) if poll.show_totals_now?)
        }
      }
    end
  end

  def build_activitypub_content
    content = object.content.blank? ? object.content : auto_link_urls(object.content)
    with_quote_fallback(content)
  end

  # 引用を理解しないサーバでも何を引用したかわかるよう、本文が引用元にリンクしていなければ
  # 「RE: URL」の段落を先頭に付ける(Mastodon 4.5と同じ。対応するクライアントやサーバはquote-inlineを隠す)
  def with_quote_fallback(content)
    quoted = quote_post&.quoted_object
    return content unless quoted

    url = quoted.public_url.presence || quoted.ap_id
    return content if [url, quoted.ap_id].uniq.any? { |link| content.to_s.include?(ERB::Util.html_escape(link)) }

    escaped = ERB::Util.html_escape(url)
    %(<p class="quote-inline">RE: <a href="#{escaped}">#{escaped}</a></p>#{content})
  end

  def quote_post
    return @quote_post if defined?(@quote_post)

    @quote_post = object.quote_posts.first
  end

  def build_audience_list(type)
    ActivityBuilders::AudienceBuilder.new(object).build(type)
  end

  def build_attachment_list
    ActivityBuilders::AttachmentBuilder.new(object).build
  end

  def build_tag_list
    ActivityBuilders::TagBuilder.new(object).build
  end

  def source_data
    {
      'content' => object.content_plaintext,
      'mediaType' => 'text/plain'
    }
  end

  # このサーバの投稿は、他サーバがたどれるコレクション(idと、作者自身の返信を載せた最初のページ)にする。
  # 他サーバの投稿は、件数だけを出す
  def replies_collection_data
    count = { 'totalItems' => object.replies_count || 0 }
    return { 'type' => 'Collection' }.merge(count) unless object.local?

    RepliesCollectionSerializer.new(object).embedded.merge(count)
  end

  def conversation_uri
    return object.conversation_ap_id if object.conversation_ap_id.present?

    "tag:#{Rails.application.config.activitypub.domain},#{object.published_at.strftime('%Y-%m-%d')}:objectId=#{object.id}:objectType=Conversation"
  end

  def likes_collection_data
    {
      'id' => "#{object.ap_id}/likes",
      'type' => 'Collection',
      'totalItems' => object.favourites_count
    }
  end

  def shares_collection_data
    {
      'id' => "#{object.ap_id}/shares",
      'type' => 'Collection',
      'totalItems' => object.reblogs_count
    }
  end

  def add_quote_data(data)
    return unless quote_post&.quoted_object

    quoted_ap_id = quote_post.quoted_object.ap_id
    data['quote'] = quoted_ap_id # FEP-044f(Mastodon 4.5以降はこれと承認の証明で引用を表示する)
    data['quoteUrl'] = quoted_ap_id
    data['_misskey_quote'] = quoted_ap_id
    data['quoteUri'] = quoted_ap_id # Fedibird互換
    data['quoteAuthorization'] = quote_post.quote_authorization_url if quote_post.approved?
  end

  def build_interaction_policy
    QuotePolicy.new(object).to_interaction_policy
  end

  def add_post_context(data)
    data['@context'] = POST_CONTEXT
    data
  end
end
