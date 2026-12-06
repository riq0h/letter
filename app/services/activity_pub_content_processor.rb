# frozen_string_literal: true

class ActivityPubContentProcessor
  include TextLinkingHelper
  include ActorAttachmentProcessing

  # @の直前の文字は、リンクにするとき(TextLinkingHelper::MENTION_PATTERN)と同じ決まりで見る
  MENTION_HANDLE_PATTERN = /#{TextLinkingHelper::MENTION_LOOKBEHIND}@([a-zA-Z0-9_.-]+)(?:@([a-zA-Z0-9.-]+\.[a-zA-Z]{2,}))?/

  def initialize(object)
    @object = object
  end

  # 本文に書かれたメンションの表記を [username, domain] の並びで返す(domain が無い表記は nil)。
  # リンクにするときと同じ順で、URLを先に除く。URLの中の @user@domain はメンションにしない
  # (MastodonのAccount::MENTION_REもURLの中を拾わない)。html が真なら、<a>の中も見ない。
  # クライアントが書いた文は、< や > があってもプレーンテキストなので、html: false で呼ぶ
  def self.mention_handles(content, html:)
    return [] if content.blank? || content.exclude?('@')

    text = html ? content.gsub(/<a\b[^>]*>.*?<\/a>/mi, '') : content
    text.gsub(TextLinkingHelper::URL_PATTERN, ' ').scan(MENTION_HANDLE_PATTERN)
  end

  # HTMLの本文にあるメンションのリンク(class に mention があり、hashtag が無い <a>)のリンク先。
  # 自分の投稿では、リンク先はメンションした相手の ap_id
  def self.mention_link_urls(html)
    return [] unless html.to_s.include?('mention') && html.include?('<') && html.include?('>')

    urls = Nokogiri::HTML5.fragment(html).css('a[href]').filter_map do |link|
      classes = link['class'].to_s.split
      link['href'] if classes.include?('mention') && classes.exclude?('hashtag')
    end
    urls.uniq
  rescue ArgumentError
    # 入れ子が深すぎるなど解析できないHTMLは、リンクにもしないので、リンクからは探さない
    []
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
  # 記録は本文から作り直し、編集で本文から消えたメンション・ハッシュタグは外す(MastodonのUpdateStatusServiceが
  # ProcessMentionsService・ProcessHashtagsServiceを呼び直すのと同じ)。
  # 他サーバの投稿には使わない(本文は届いたまま保存し、メンション・タグは tag から記録する)
  def process_text_content
    sync_mentions
    sync_hashtags
    return if content.blank?

    process_links

    wrapped_content = linked_content
    object.update_column(:content, wrapped_content) if wrapped_content != content
    # 本文はリンクにしたHTMLになった。同じ投稿をこの後に保存し直すとき(DMの会話を付けるときなど)は、
    # クライアントが書いた文として扱わない
    object.content_from_client = false
  end

  # 保存する形の本文。URL・メンション・ハッシュタグをリンクにして、段落で包む(自分の投稿だけ)
  def linked_content
    return content if content.blank?

    linked = html_content? ? link_html(normalized_html_content) : link_plain_text(plain_text)
    # ActivityPub標準に従ってpタグで囲む
    wrap_content_in_p(linked)
  end

  def public_url
    if object.ap_id.present? && !object.local?
      # bsky.brid.gyの場合はBlueskyの実際のURLに変換
      return convert_bsky_bridge_url(object.ap_id) if object.ap_id.include?('bsky.brid.gy')

      # 他サーバの投稿は、文書の url(人が開くページ)を返し、無ければ ap_id を返す
      # (MastodonのActivityPub::TagManager#url_for と同じ)。古い記録には、配列やLinkを文字にした url が
      # 残っているので、http(s)のURLとして読めるときだけ使う
      return ActivityPubOrigin.http_url(object.url) || object.ap_id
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

  # 本文のメンションを記録し、本文に無いメンションを外す。外した相手は、APIの mentions にも、
  # 配信する文書の tag・宛先にも出ない(Mastodonは外したメンションを通知しないメンションとして残すが、
  # letterにはその区別が無いので記録を消す)
  def sync_mentions
    targets = mentioned_in_content.uniq.reject { |target_actor| unmentionable?(target_actor) }
    object.mentions.where.not(actor_id: targets.map(&:id)).delete_all
    targets.each { |target_actor| create_mention(target_actor) }
    # 読み込み済みの関連を捨てる。編集の後の配送先や応答に、外したメンションが残らないようにする
    object.mentions.reset
    object.mentioned_actors.reset
  end

  # 本文が指すメンションの相手。@username@domain の表記の相手と、HTMLの本文では、すでにあるメンションのリンクの相手
  # (リンクにした後の本文を処理し直しても、メンションが外れないように)。プレーンテキストに書かれた <a> は文字なので見ない
  def mentioned_in_content
    html = html_content?
    actors = self.class.mention_handles(content, html: html).filter_map { |username, domain| find_actor(username, domain) }
    html ? actors + linked_mention_actors : actors
  end

  # 本文にあるメンションのリンクの、リンク先のアカウント
  def linked_mention_actors
    urls = self.class.mention_link_urls(content)
    urls.empty? ? [] : Actor.where(ap_id: urls).to_a
  end

  # 本文のハッシュタグを記録し、本文に無いハッシュタグを外す(MastodonのProcessHashtagsServiceと同じ)。
  # 外したタグは、タグのタイムラインにも、配信する文書の tag にも出ない
  def sync_hashtags
    tags = hashtag_names.filter_map { |tag_name| Tag.find_or_create_by_display_name(tag_name) }.uniq
    # タグの使用数を減らすため、1件ずつ消す(ObjectTagのafter_destroy)
    object.object_tags.where.not(tag_id: tags.map(&:id)).destroy_all
    tags.each { |tag| object.object_tags.find_or_create_by(tag: tag) }
    object.object_tags.reset
    object.tags.reset
  end

  # リンクにするのと同じ形にした本文から探す。付けるタグとリンクが食い違わないようにする
  def hashtag_names
    return [] unless content.to_s.match?(/[#＃]/)

    if html_content?
      HashtagExtractor.extract_hashtags_from_html(normalized_html_content)
    else
      HashtagExtractor.extract_hashtags(plain_text)
    end
  end

  # 本文をHTMLとして扱うか。クライアントが書いた文(content_from_client)は、< や > があってもプレーンテキスト
  # (Mastodonと同じく、自分の投稿の文はHTMLとして解釈しない)。それ以外の本文は、< と > があればHTMLとみなす
  # (保存した後の形の本文を、もう一度処理するとき)
  def html_content?
    return false if object.content_from_client

    content.to_s.include?('<') && content.to_s.include?('>')
  end

  # リンクにするプレーンテキスト。クライアントが書いた文は、前後の空白を除いて書かれたまま使う
  # (タグに見える部分も実体参照も文字のまま)。それ以外は、タグを除いて実体参照を文字に戻す
  def plain_text
    object.content_from_client ? content.to_s.strip : strip_tags_to_plain_text(content)
  end

  def normalized_html_content
    decode_html_entities(normalize_html_structure(content))
  end

  def process_links
    LinkPreviewScheduler.schedule(object)
  end

  def create_mention(target_actor)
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
