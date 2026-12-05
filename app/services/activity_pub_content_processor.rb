# frozen_string_literal: true

class ActivityPubContentProcessor
  include TextLinkingHelper
  include ActorAttachmentProcessing

  MENTION_HANDLE_PATTERN = /@([a-zA-Z0-9_.-]+)(?:@([a-zA-Z0-9.-]+\.[a-zA-Z]{2,}))?/

  def initialize(object)
    @object = object
  end

  # 本文に書かれたメンションの表記を [username, domain] の並びで返す(domain が無い表記は nil)。
  # リンクにするときと同じ順で、URLを先に除く。URLの中の @user@domain はメンションにしない
  # (MastodonのAccount::MENTION_REもURLの中を拾わない)。HTMLでは、<a>の中も見ない
  def self.mention_handles(content)
    return [] if content.blank? || content.exclude?('@')

    text = if content.include?('<') && content.include?('>')
             content.gsub(/<a\b[^>]*>.*?<\/a>/mi, '')
           else
             content
           end
    text.gsub(TextLinkingHelper::URL_PATTERN, ' ').scan(MENTION_HANDLE_PATTERN)
  end

  def display_content
    return content_plaintext if content.blank?
    return content_plaintext unless sensitive?

    summary.presence || 'Sensitive content'
  end

  def content_plaintext
    return '' if content.blank?

    # HTMLタグを除去してプレーンテキストを取得
    ActionController::Base.helpers.strip_tags(content)
  end

  # 自分の投稿の本文から、メンション・ハッシュタグを記録し、リンクにして保存する。
  # 他サーバの投稿には使わない(本文は届いたまま保存し、メンション・タグは tag から記録する)
  def process_text_content
    return if content.blank?

    # テキスト内容の処理を実行
    extract_mentions
    extract_hashtags
    process_links

    wrapped_content = linked_content
    object.update_column(:content, wrapped_content) if wrapped_content != content
  end

  # 保存する形の本文。URL・メンション・ハッシュタグをリンクにして、段落で包む(自分の投稿だけ)
  def linked_content
    return content if content.blank?

    linked = if html_content?
               link_html(normalized_html_content)
             else
               link_plain_text(strip_tags_to_plain_text(content))
             end
    # ActivityPub標準に従ってpタグで囲む
    wrap_content_in_p(linked)
  end

  def public_url
    if object.ap_id.present? && !object.local?
      # bsky.brid.gyの場合はBlueskyの実際のURLに変換
      return convert_bsky_bridge_url(object.ap_id) if object.ap_id.include?('bsky.brid.gy')

      return object.ap_id
    end

    return nil unless object.actor&.username

    # クライアント向けにはAPI形式のURLを返す（ブラウザアクセス時はコントローラでリダイレクト）
    base_url = Rails.application.config.activitypub.base_url
    "#{base_url}/users/#{object.actor.username}/posts/#{object.id}"
  rescue StandardError => e
    Rails.logger.warn "Failed to generate public_url for object #{object.id}: #{e.message}"
    object.ap_id.presence || ''
  end

  private

  attr_reader :object

  def convert_bsky_bridge_url(bridge_url)
    # bsky.brid.gyのブリッジURLを実際のBlueskyURLに変換
    post_id = extract_bluesky_post_id(bridge_url)
    return bridge_url unless post_id

    # ActorからBlueskyハンドルを取得
    bluesky_handle = extract_bluesky_handle_from_actor
    return bridge_url unless bluesky_handle

    # BlueskyのURLを構築
    "https://bsky.app/profile/#{bluesky_handle}/post/#{post_id}"
  rescue StandardError => e
    Rails.logger.warn "Failed to convert bsky.brid.gy URL #{bridge_url}: #{e.message}"
    bridge_url
  end

  def extract_bluesky_post_id(bridge_url)
    # URLの最後の部分（post ID）を抽出
    match = bridge_url.match(/\/app\.bsky\.feed\.post\/([^\/?#]+)/)
    match&.[](1)
  end

  def extract_bluesky_handle_from_actor
    # bsky.brid.gyのActorからBlueskyハンドルを取得
    actor = object.actor
    return nil unless actor

    # まずusernameを試す
    username = actor.username
    if username&.exclude?('did:plc:')
      # usernameがDID形式でない場合は、それをBlueskyハンドルとして使用
      return username
    end

    # preferredUsernameがあれば使用
    return actor.preferred_username if actor.respond_to?(:preferred_username) && actor.preferred_username.present?

    nil
  end

  delegate :content, :summary, :sensitive?, to: :object

  def extract_mentions
    self.class.mention_handles(content).each { |username, domain| create_mention(username, domain) }
  end

  # リンクにするのと同じ形にした本文から探す。付けるタグとリンクが食い違わないようにする
  def extract_hashtags
    return unless content.match?(/[#＃]/)

    tag_names = if html_content?
                  HashtagExtractor.extract_hashtags_from_html(normalized_html_content)
                else
                  HashtagExtractor.extract_hashtags(strip_tags_to_plain_text(content))
                end
    tag_names.each { |tag_name| create_hashtag(tag_name) }
  end

  def html_content?
    content.include?('<') && content.include?('>')
  end

  def normalized_html_content
    decode_html_entities(normalize_html_structure(content))
  end

  def process_links
    LinkPreviewScheduler.schedule(object)
  end

  def create_mention(username, domain)
    target_actor = find_actor(username, domain)
    return unless target_actor
    return if unmentionable?(target_actor)

    # 重複を防ぐためにトランザクション内で処理
    object.mentions.find_or_create_by(actor: target_actor)
  rescue ActiveRecord::RecordNotUnique
    # UNIQUE制約違反の場合は既存のレコードを返す
    object.mentions.find_by(actor: target_actor)
  end

  # 自分の投稿では、ブロックした相手・ドメインブロックしたサーバの相手・凍結したアカウントをメンションしない
  # (MastodonのProcessMentionsServiceと同じ)。メンションすると、その相手に投稿が届く
  def unmentionable?(target_actor)
    return false unless object.local?
    return false if target_actor.local?

    author = object.actor
    target_actor.suspended? || author.blocking?(target_actor) || author.domain_blocking?(target_actor.domain)
  end

  def create_hashtag(tag_name)
    # ハッシュタグ作成処理
    tag = Tag.find_or_create_by_display_name(tag_name)
    return unless tag

    object.object_tags.find_or_create_by(tag: tag)
  end

  # 保存の前に取りに行ったアカウント(MentionAccountResolver)があれば、それを使う
  def find_actor(username, domain)
    resolved_mention_actor(username, domain) || Actor.find_handle(username, domain)
  end

  def resolved_mention_actor(username, domain)
    return nil if domain.blank? || object.resolved_mention_actors.blank?

    object.resolved_mention_actors[MentionAccountResolver.key(username, domain)]
  end

  # 本文のメンションのリンク先。保存の前に取りに行ったアカウントは、書かれた表記と名前が違っていても
  # そのアカウントのURLにする
  def build_mention_url(username, domain)
    actor_url = resolved_mention_actor(username, domain)&.ap_id
    return actor_url if actor_url&.start_with?('https://', 'http://')

    super
  end

  def normalize_html_structure(content)
    return content if content.blank?

    content.gsub('<p><div>', '<div>')
           .gsub('</div></p>', '</div>')
           .gsub('<p></p>', '')
  end

  def wrap_content_in_p(content)
    return content if content.blank?

    trimmed_content = content.strip

    # 既にpタグで囲まれている場合はそのまま返す
    return content if trimmed_content.start_with?('<p') && trimmed_content.end_with?('</p>')

    # ブロック要素で始まる場合は pタグで囲まない
    block_elements = %w[<div <article <section <aside <nav <main <header <footer <figure <blockquote <ul <ol <dl <table <form]
    return content if block_elements.any? { |element| trimmed_content.start_with?(element) }

    "<p>#{content}</p>"
  end
end
