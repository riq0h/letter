# frozen_string_literal: true

class ActorSerializer
  include UrlBuildable
  include TextLinkingHelper

  # アクター文書で使う語の定義(Mastodonのアクター文書と同じ)。alsoKnownAs は前に置く cid/v1 が
  # 保護された語として定義しているので、ここでは定義し直さない(定義し直すとJSON-LDの処理系が文書を拒む)
  ACTOR_CONTEXT_TERMS = {
    'schema' => 'http://schema.org#',
    'PropertyValue' => 'schema:PropertyValue',
    'value' => 'schema:value',
    'toot' => 'http://joinmastodon.org/ns#',
    'indexable' => 'toot:indexable',
    'manuallyApprovesFollowers' => 'as:manuallyApprovesFollowers',
    'featured' => { '@id' => 'toot:featured', '@type' => '@id' },
    'featuredTags' => { '@id' => 'toot:featuredTags', '@type' => '@id' },
    'movedTo' => { '@id' => 'as:movedTo', '@type' => '@id' },
    'attributionDomains' => { '@id' => 'toot:attributionDomains', '@container' => '@set' },
    # プロフィールのタブの設定(Mastodon 4.6 以降が読む)
    'showFeatured' => 'toot:showFeatured',
    'showMedia' => 'toot:showMedia',
    'showRepliesInMedia' => 'toot:showRepliesInMedia',
    # FEP-2c59 の webfinger。語の定義は https://purl.archive.org/socialweb/webfinger と同じ
    # (受け取る側がその文書を取りに行かなくて済むよう、ここに書く)
    'webfinger' => {
      '@id' => 'https://purl.archive.org/socialweb/webfinger#webfinger',
      '@type' => 'http://www.w3.org/2001/XMLSchema#string'
    },
    'focalPoint' => {
      '@container' => '@list',
      '@id' => 'toot:focalPoint'
    },
    'gts' => 'https://gotosocial.org/ns#',
    'interactionPolicy' => { '@id' => 'gts:interactionPolicy', '@type' => '@id' },
    'canFeature' => { '@id' => 'https://w3id.org/fep/7aa9#canFeature', '@type' => '@id' },
    'automaticApproval' => { '@id' => 'gts:automaticApproval', '@type' => '@id' }
  }.freeze

  # プロフィール欄のURLの先頭のうち、表示では隠す部分と、表示する長さ(MastodonのTextFormatterと同じ)
  PROFILE_LINK_PREFIX = /\Ahttps?:\/\/(www\.)?/
  # 値全体が1つのURL(空白を含まない)のときだけリンクにする
  PROFILE_LINK_VALUE = /\Ahttps?:\/\/\S+\z/
  PROFILE_LINK_DISPLAY_LENGTH = 30

  def initialize(actor)
    @actor = actor
  end

  def to_activitypub(request = nil)
    base_activitypub_data(request)
      .merge(activitypub_migration_data)
      .merge(activitypub_links(request))
      .merge(activitypub_images(request))
      .merge(activitypub_attachments)
      .merge(activitypub_tags)
      .compact
  end

  private

  attr_reader :actor

  def base_activitypub_data(request = nil)
    base_url = get_base_url(request)
    actor_url = "#{base_url}/users/#{actor.username}"

    {
      '@context' => Rails.application.config.activitypub.context_url + [
        'https://w3id.org/security/v1',
        # FEP-521a: Multikey(assertionMethod)用のControlled Identifiersコンテキスト
        'https://www.w3.org/ns/cid/v1',
        ACTOR_CONTEXT_TERMS
      ],
      'type' => actor.actor_type || 'Person',
      'id' => actor_url,
      # FEP-2c59: このアカウントのハンドル(Mastodonと同じく acct: を付けない形)。受け取る側は、
      # preferredUsername と id のホストから組み立てる代わりにこの値を使い、WebFingerで折り返して確かめる
      'webfinger' => "#{actor.username}@#{Rails.application.config.activitypub.domain}",
      'preferredUsername' => actor.username,
      'name' => convert_emoji_html_to_shortcode(actor.display_name),
      'summary' => convert_emoji_html_to_shortcode(auto_link_urls(actor.note || '')),
      'url' => actor_url,
      'discoverable' => actor.discoverable,
      # 公開の投稿を他サーバの全文検索に載せてよいか。見つけやすさ(discoverable)とは別の設定(Mastodonと同じ)
      'indexable' => actor.indexable || false,
      'manuallyApprovesFollowers' => actor.manually_approves_followers,
      # 他サーバの人が、このアカウントを自分のコレクションに載せてよいか(FEP-7aa9。Mastodon 4.6以降が読む)
      'interactionPolicy' => FeaturePolicy.new(actor).to_interaction_policy,
      'showFeatured' => actor.show_featured,
      'showMedia' => actor.show_media,
      'showRepliesInMedia' => actor.show_media_replies,
      # このアカウントを記事の作者として載せてよいサイト。無ければ載せない(Mastodonと同じ)
      'attributionDomains' => actor.attribution_domains.presence
    }
  end

  # alsoKnownAs: 前のアカウントの URI。前のアカウントのサーバは、ここに載っているときだけ、こちらへの引っ越しを受け付ける。
  # movedTo(こちらから出ていく引っ越し)は無いので載せない
  def activitypub_migration_data
    { 'alsoKnownAs' => actor.also_known_as }
  end

  def activitypub_links(request = nil)
    base_url = get_base_url(request)
    actor_url = "#{base_url}/users/#{actor.username}"

    {
      'inbox' => "#{actor_url}/inbox",
      'outbox' => "#{actor_url}/outbox",
      'followers' => "#{actor_url}/followers",
      'following' => "#{actor_url}/following",
      'featured' => "#{actor_url}/collections/featured",
      'featuredTags' => "#{actor_url}/collections/tags",
      'endpoints' => {
        'sharedInbox' => "#{base_url}/inbox"
      },
      'publicKey' => {
        'id' => "#{actor_url}#main-key",
        'owner' => actor_url,
        'publicKeyPem' => actor.public_key
      },
      # FEP-521a: 同じRSA鍵をMultikey形式でも公開する(publicKeyは非推奨方向のため併記)
      'assertionMethod' => [
        {
          'id' => "#{actor_url}#main-key",
          'type' => 'Multikey',
          'controller' => actor_url,
          'publicKeyMultibase' => MultikeyCodec.encode_rsa(OpenSSL::PKey::RSA.new(actor.public_key))
        }
      ]
    }
  end

  def activitypub_images(_request = nil)
    {
      'icon' => build_image_object(actor.avatar_url, actor.avatar, actor.avatar_description),
      'image' => build_image_object(actor.header_url, actor.header, actor.header_description)
    }
  end

  # 画像の説明(代替テキスト)は summary に出す(MastodonのActivityPub::ImageSerializerと同じ)。
  # 説明を出すのは、設定した画像があるときだけ(既定のアイコンには付けない)
  def build_image_object(url, attachment, description)
    return nil unless url

    obj = { 'type' => 'Image', 'url' => url }
    obj['mediaType'] = attachment.blob.content_type if attachment.attached? && attachment.blob&.content_type
    obj['summary'] = description if attachment.attached? && description.present?
    obj
  end

  def activitypub_attachments
    return {} if actor.fields.blank?

    begin
      links = JSON.parse(actor.fields)
      attachments = links.filter_map do |link|
        next if link['name'].blank? || link['value'].blank?

        attachment = {
          'type' => 'PropertyValue',
          'name' => convert_emoji_html_to_shortcode(link['name']),
          'value' => format_profile_link_value_for_activitypub(link['value'])
        }
        verified = link['verified_at'] || link['verifiedAt']
        attachment['verified_at'] = verified if verified
        attachment
      end

      attachments.empty? ? {} : { 'attachment' => attachments }
    rescue JSON::ParserError
      {}
    end
  end

  def activitypub_tags
    emoji_tags = extract_actor_emojis
    emoji_tags.empty? ? {} : { 'tag' => emoji_tags }
  end

  def extract_actor_emojis
    # display_name、note、fieldsからemoji shortcodeを抽出
    text_content = [actor.display_name, actor.note].compact.join(' ')

    # fieldsからもemoji shortcodeを抽出
    if actor.fields.present?
      begin
        fields_data = JSON.parse(actor.fields)
        field_content = fields_data.map { |f| [f['name'], f['value']].compact.join(' ') }.join(' ')
        text_content += " #{field_content}"
      rescue JSON::ParserError
        # JSON解析エラーの場合は無視
      end
    end

    # EmojiPresenter経由で絵文字を抽出し、投稿のtagと同じ形(idは /emojis/:shortcode)で出す
    emojis = EmojiPresenter.extract_emojis_from(text_content)
    emojis.map { |emoji| ActivityBuilders::TagBuilder.emoji_tag(emoji) }
  rescue StandardError => e
    Rails.logger.warn "Failed to extract actor emojis for actor #{actor.id}: #{e.message}"
    []
  end

  def format_profile_link_value_for_activitypub(value)
    converted_value = convert_emoji_html_to_shortcode(value)
    return converted_value unless converted_value.match?(PROFILE_LINK_VALUE)

    shortened_profile_link(converted_value)
  end

  # Mastodonの TextFormatter.shortened_link と同じ形のリンク。Mastodonは、値がリンク1つだけで、その文字列全体が
  # hrefと一致するときに限って、リンク先のrel="me"を確かめて認証済みにする。先頭のスキームと長すぎる末尾は
  # invisibleのspanで隠し、表示は短いまま保つ
  def shortened_profile_link(url)
    prefix = url[PROFILE_LINK_PREFIX]
    display = url[prefix.length, PROFILE_LINK_DISPLAY_LENGTH]
    suffix = url[(prefix.length + PROFILE_LINK_DISPLAY_LENGTH)..].to_s
    if suffix.length == 1
      display += suffix
      suffix = ''
    end

    %(<a href="#{CGI.escapeHTML(url)}" target="_blank" rel="nofollow noopener me" translate="no">) +
      %(<span class="invisible">#{CGI.escapeHTML(prefix)}</span>) +
      %(<span class="#{'ellipsis' if suffix.present?}">#{CGI.escapeHTML(display)}</span>) +
      %(<span class="invisible">#{CGI.escapeHTML(suffix)}</span></a>)
  end

  def get_base_url(_request = nil)
    # 常に設定からのドメインを使用（.envで設定されたACTIVITYPUB_DOMAINを優先）
    build_url_from_config
  end
end
