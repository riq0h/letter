# frozen_string_literal: true

require 'English'
module TextLinkingHelper
  # URLに使える文字。全角＜＞もURLの区切りとして扱う。丸括弧は、URLの中で対になっているものだけを含める
  # (Mastodon 4.5 までの twitter_regex.rb の valid_general_url_path_chars・valid_url_balanced_parens と同じ考え方)
  URL_CHAR = %q([^\s<>＜＞"'()])
  # URLの最後の文字にしないもの。URLに続けて書いた文の句読点や閉じ括弧を、リンクに含めない
  # (Mastodon 4.5 までの valid_url_path_ending_chars と同じ考え方。日本語の「。」「、」なども加える)。URLの途中にあるものは含める
  URL_LAST_CHAR = %q([^\s<>＜＞"'()!?*;:,.\[\]「」『』（）【】〔〕［］｛｝〈〉《》。、．，！？：；…])
  # 対になった丸括弧。中の入れ子は1段まで
  URL_PARENS = "\\(#{URL_CHAR}*(?:\\(#{URL_CHAR}*\\)#{URL_CHAR}*)*\\)".freeze
  URL_REST = "(?:#{URL_CHAR}|#{URL_PARENS})*(?:#{URL_LAST_CHAR}|#{URL_PARENS})".freeze
  # www.で始まるURLも対象にする
  URL_PATTERN = /(https?:\/\/#{URL_REST}|www\.#{URL_REST})/
  # ASCIIの英数字・_ の直後(user@host の形)と、/ や = の直後(スキームの無いURLの途中など)の@は、
  # メンションの始まりにしない(MastodonのAccount::MENTION_REと同じ)。日本語などASCII以外の文字の直後は
  # メンションにする(日本語の文は空白を入れずに続けて書く。Mastodonは文字全般の直後を除く)
  MENTION_LOOKBEHIND = /(?<![=\/\w])/
  MENTION_PATTERN = /#{MENTION_LOOKBEHIND}@([a-zA-Z0-9_.-]+)@([a-zA-Z0-9.-]+\.[a-zA-Z]{2,})/
  # リンクにしてよいテキスト。リンクの内側と、中身がそのまま出力される要素の内側は除く
  LINKABLE_TEXT_XPATH = 'descendant-or-self::text()[not(ancestor::a or ancestor::script or ancestor::style or ancestor::textarea or ' \
                        'ancestor::title or ancestor::xmp or ancestor::iframe or ancestor::noembed or ' \
                        'ancestor::noframes or ancestor::noscript or ancestor::plaintext)]'

  # リンクにした部分。テキストのままの部分(String)と区別する。source はリンクにした元の文字列
  LinkMarkup = Struct.new(:html, :source)

  def auto_link_urls(text)
    return ''.html_safe if text.blank?

    linked_text = if text.include?('<') && text.include?('>')
                    # 無害化を最後に通す。リンク化の結果も含めて、出力は必ず許可リストの範囲に収まる
                    sanitize_html_for_display(link_html(text))
                  else
                    link_plain_text(strip_tags_to_plain_text(text))
                  end
    linked_text.html_safe
  end

  # HTMLのテキストの部分にあるURL・メンション・ハッシュタグをリンクにする。
  # 解析した木のテキストノードだけを書き換える。HTMLの文字列を正規表現で加工すると、
  # 属性値の中の > や URL をタグの外と見誤り、属性値の中に <a> を差し込んでしまうため
  def link_html(html)
    return html if html.blank?

    fragment = Nokogiri::HTML5.fragment(html)
    changed = rewrite_split_url_links(fragment)
    changed = rewrite_mention_cards(fragment) || changed
    changed = link_text_nodes(fragment) || changed

    changed ? fragment.to_html : html
  rescue ArgumentError => e
    # 入れ子が深すぎるなど、解析できないHTMLはリンクにせず返す
    Rails.logger.warn "Skipped linking unparsable HTML: #{e.message}"
    html
  end

  # タグを含まないテキストをエスケープし、URL・メンション・ハッシュタグをリンクにしたHTMLを返す
  def link_plain_text(plain_text)
    # 改行の<br>への変換はリンクにした後に行う(URLの中に<br>が混ざらない)
    render_link_segments(link_segments(plain_text)).gsub("\n", '<br>')
  end

  # タグを含まないテキストをエスケープし、URLだけをリンクにしたHTMLを返す。
  # エスケープの前に区切るので、URLのすぐ後ろの引用符(&quot; になる)がリンクに混ざらない
  def link_urls_in_plain_text(plain_text)
    segments = split_link_segments([plain_text], URL_PATTERN) { |match| url_link_markup(ERB::Util.html_escape(match[0])) }
    render_link_segments(segments).gsub("\n", '<br>')
  end

  # 絵文字HTMLタグ (<img ... alt=":shortcode:" ...>) をショートコード形式 (:shortcode:) に変換
  def convert_emoji_html_to_shortcode(text)
    return text if text.blank?

    text.gsub(/<img[^>]*alt=":([^"]+):"[^>]*\/?>/, ':\1:')
  end

  # リンク(<a>)か、リンクになっていない素のURL(ローカル投稿など)
  LINK_OR_BARE_URL = /(<a\b[^>]*>.*?<\/a>)|(https?:\/\/#{URL_REST})/mi
  # 最後の ; を欠いた文字実体(&quot・&#39 など)
  HTML_ENTITY_STUB = /&(?:[a-z]+|#\d+|#x\h+)\z/i
  # 引用を理解しないサーバ向けに引用元を示す「RE: URL」の段落(Mastodon 4.5の quote-inline)。中のリンクは引用元なので、
  # リンクのプレビューにしない(引用と同じ投稿のカードが並ぶ)
  QUOTE_INLINE_BLOCK = /<(p|span)\b[^>]*\bclass="[^"]*\bquote-inline\b[^"]*"[^>]*>.*?<\/\1>/mi
  # ハッシュタグとメンションのリンク(マイクロフォーマット)。プレビューにしない(Mastodonの FetchLinkCardService#skip_link? と同じ)
  NON_PREVIEW_LINK_CLASS = /\b(?:hashtag|mention|u-url|h-card)\b/i
  # プレビューにしないサイト。サブドメインも含む
  NON_PREVIEW_DOMAINS = %w[bsky.app bsky.social bsky.brid.gy].freeze

  # 本文中のURLを出てくる順に返す。リンクはリンク先(href)を使う。
  # リンクの表示文字列は「https://example.com/long-artic...」のように途中で切られていることがあるので使わない
  def extract_urls_from_content(content)
    return [] if content.blank?

    urls = content.gsub(QUOTE_INLINE_BLOCK, '').scan(LINK_OR_BARE_URL).filter_map do |link, bare_url|
      # 本文はHTMLなので、URLのすぐ後ろの引用符などは &quot; と書かれている。最後の ; はURLに含めないので、
      # 残った文字実体の切れ端(&quot)を落とす
      link ? preview_link_target(link) : bare_url.sub(HTML_ENTITY_STUB, '')
    end

    # 本文はHTMLなので、URL中の & などは &amp; と書かれている。元の文字に戻してから使う
    urls.map { |url| CGI.unescapeHTML(url) }.uniq.select { |url| valid_preview_url?(url) }
  end

  # 表示するリンクプレビュー。同じページの中で同じURLを2度読まない
  def link_preview_for_display(url)
    displayed_link_previews.fetch(url) { displayed_link_previews[url] = LinkPreview.for_display(url) }
  end

  def valid_preview_url?(url)
    return false if url.blank?

    begin
      uri = URI.parse(url)
      return false unless %w[http https].include?(uri.scheme)
      return false if uri.host.blank?

      # 有効なTLDを持つドメインか確認（例: "www." のような不完全なドメインを除外）
      return false unless uri.host.match?(/\.[a-z]{2,}\z/i)

      # Blueskyのドメイン(とそのサブドメイン)は除外
      host = uri.host.downcase
      return false if NON_PREVIEW_DOMAINS.any? { |domain| host == domain || host.end_with?(".#{domain}") }

      # クラスの付いていないメンションのリンクに備えて、アカウントのページ(/users/username・/@username)だけを除外する。
      # その下のページ(/@author/記事 や 投稿のページ)は除外しない
      return false if /\A\/(?:users\/[^\/]+|@[^\/]+)\/?\z/.match?(uri.path)

      # ハッシュタグリンクは除外
      # /tags/hashtag 形式のパスを除外
      return false if /^\/tags\//.match?(uri.path)

      # 画像・動画・音声ファイルは除外
      path = uri.path.downcase
      media_extensions = %w[.jpg .jpeg .png .gif .webp .mp4 .mp3 .wav .avi .mov .pdf]
      return false if media_extensions.any? { |ext| path.end_with?(ext) }

      true
    rescue URI::InvalidURIError
      false
    end
  end

  private

  def displayed_link_previews
    @displayed_link_previews ||= {}
  end

  # ハッシュタグとメンションのリンク(classが hashtag・mention・u-url・h-card のもの、relが tag のもの)は
  # プレビューの対象にしない
  def preview_link_target(link)
    opening_tag = link[/\A<a\b[^>]*>/i]
    return if opening_tag[/\bclass=["']([^"']*)["']/i, 1]&.match?(NON_PREVIEW_LINK_CLASS)
    return if opening_tag[/\brel=["']([^"']*)["']/i, 1]&.split&.include?('tag')

    href = opening_tag[/href=["']([^"']+)["']/i, 1]
    href unless href.nil? || href.start_with?('/tags/')
  end

  # 表示・配送するHTMLを、APIで返すものと同じ許可リスト(StrictHtmlSanitizer。Mastodonの
  # Sanitize::Config::MASTODON_STRICT にそろえた許可リスト)に絞る。画像・見出し・div や、サイトのCSSのclassは残らない
  def sanitize_html_for_display(html)
    fragment = StrictHtmlSanitizer.fragment(html)
    adjust_links_for_display(fragment)
    fragment.to_html
  rescue ArgumentError => e
    # 入れ子が深すぎるなど、解析できないHTMLは文字として返す(ページ全体をエラーにしない)
    Rails.logger.warn "Escaped unparsable HTML: #{e.message}"
    ERB::Util.html_escape(html)
  end

  # 本文のリンクの rel="me" は外す(Mastodonと同じ)。残すと、このサーバのページが、本文を書いた相手の
  # リンクの持ち主確認(rel="me" の相互リンク)に使われる。
  # このサーバのページ(タグ・メンションなど)へのリンクは、新しいタブで開かない
  def adjust_links_for_display(fragment)
    local_prefix = "#{Rails.application.config.activitypub.base_url}/"

    fragment.css('a[href]').each do |link|
      link['rel'] = (link['rel'].to_s.split - ['me']).join(' ')
      link.remove_attribute('target') if link['href'].start_with?(local_prefix)
    end
  end

  def strip_tags_to_plain_text(text)
    CGI.unescapeHTML(ActionView::Base.full_sanitizer.sanitize(text).strip)
  end

  # テキストを、そのままの部分(String)とリンクにした部分(LinkMarkup)の並びに分ける。
  # URL → メンション → ハッシュタグの順に、まだリンクになっていない部分だけをリンクにするので、
  # URLの中の @user@host や # が別のリンクになることはない。
  # ハッシュタグは、投稿に付けるタグと同じく HashtagExtractor が文字列全体で見つけたもの(hashtags)を使う。
  # 区切った断片の先頭(URL・メンションの直後)を行頭とみなさないため
  def link_segments(text, hashtags = HashtagExtractor.extract_hashtags_with_indices(text))
    segments = split_link_segments([text], URL_PATTERN) { |match| url_link_markup(ERB::Util.html_escape(match[0])) }
    segments = split_link_segments(segments, MENTION_PATTERN) { |match| mention_link_markup(match[1], match[2]) }
    split_hashtag_segments(segments, hashtags)
  end

  def split_link_segments(segments, pattern)
    segments.flat_map do |segment|
      next [segment] unless segment.is_a?(String)

      pieces = []
      last = 0
      segment.scan(pattern) do
        match = Regexp.last_match
        pieces << segment[last...match.begin(0)] << LinkMarkup.new(yield(match), match[0])
        last = match.end(0)
      end
      pieces << segment[last..]
    end
  end

  # そのままの部分のうち、hashtags(文字列全体での位置)に収まるハッシュタグだけをリンクにする。
  # URL・メンションのリンクと重なるものはリンクにしない
  def split_hashtag_segments(segments, hashtags)
    offset = 0
    segments.flat_map do |segment|
      if segment.is_a?(LinkMarkup)
        offset += segment.source.length
        next [segment]
      end

      first = offset
      offset += segment.length
      split_hashtags(segment, hashtags_within(hashtags, first, segment.length))
    end
  end

  def split_hashtags(text, hashtags)
    pieces = []
    last = 0
    hashtags.each do |hashtag|
      from, to = hashtag[:indices]
      pieces << text[last...from] << LinkMarkup.new(hashtag_link_markup(hashtag[:hashtag]), text[from...to])
      last = to
    end
    pieces << text[last..]
  end

  # first から length 文字の範囲に収まるハッシュタグを、その範囲の中での位置にして返す
  def hashtags_within(hashtags, first, length)
    return [] if first.nil?

    hashtags.filter_map do |hashtag|
      from, to = hashtag[:indices]
      next if from < first || to > first + length

      { hashtag: hashtag[:hashtag], indices: [from - first, to - first] }
    end
  end

  def render_link_segments(segments)
    segments.map { |segment| segment.is_a?(LinkMarkup) ? segment.html : ERB::Util.html_escape(segment) }.join
  end

  # ハッシュタグは木全体の文字(HashtagExtractor)で探す。テキストノードの先頭(リンクやタグの直後)を
  # 行頭とみなさず、名前がタグをまたぐものはリンクにしない
  def link_text_nodes(fragment)
    text, offsets = HashtagExtractor.text_with_node_offsets(fragment)
    hashtags = HashtagExtractor.extract_hashtags_with_indices(text)

    rewrite_linkable_text(fragment) do |content, node|
      link_segments(content, hashtags_within(hashtags, offsets[node.pointer_id], content.length))
    end
  end

  # リンクの外のテキストにある文字列を、HTMLに置き換える。replacements は「探す文字列 => 置き換えるHTML」。
  # 木をたどるのは1回だけで、長い文字列を先に試す(@user より @user@host、#ruby より #rubyonrails)
  def replace_text_outside_links(fragment, replacements)
    return false if replacements.empty?

    pattern = Regexp.union(replacements.keys.sort_by { |text| -text.length })
    rewrite_linkable_text(fragment) { |text| split_link_segments([text], pattern) { |match| replacements[match[0]] } }
  end

  # リンクにしてよいテキストノードごとにブロックを呼び(文字とノードを渡す)、返ってきた並び(String と LinkMarkup)で
  # 置き換える。1か所でも置き換えたらtrue
  def rewrite_linkable_text(fragment)
    changed = false

    fragment.xpath(LINKABLE_TEXT_XPATH).each do |node|
      segments = yield(node.content, node)
      next if segments.none?(LinkMarkup)

      node.replace(Nokogiri::HTML5.fragment(render_link_segments(segments)).children)
      changed = true
    end

    changed
  end

  # escaped_url: HTMLエスケープ済みのURL
  def url_link_markup(escaped_url)
    # www.で始まる場合はhttps://を補完
    href = escaped_url.start_with?('www.') ? "https://#{escaped_url}" : escaped_url
    "<a href=\"#{href}\" target=\"_blank\" rel=\"noopener noreferrer\" " \
      "class=\"text-gray-500 hover:text-gray-700 transition-colors\">#{mask_protocol(href)}</a>"
  end

  # ActivityPub標準のh-card形式
  def mention_link_markup(username, domain)
    mention_url = build_mention_url(username, domain)
    %(<a href="#{CGI.escapeHTML(mention_url)}" class="h-card u-url mention"><span class="p-nickname">@#{CGI.escapeHTML(username)}</span></a>)
  end

  def hashtag_link_markup(tag_name)
    tag_url = "#{Rails.application.config.activitypub.base_url}/tags/#{ERB::Util.url_encode(Tag.normalize(tag_name))}"
    %(<a href="#{tag_url}" class="mention hashtag" rel="tag">#<span>#{CGI.escapeHTML(tag_name)}</span></a>)
  end

  def build_mention_url(username, domain)
    safe_username = username.gsub(/[^\w.-]/u, '')
    safe_domain = domain.gsub(/[^\w.\-:\/]/u, '')

    return '#' if safe_username.empty? || safe_domain.empty?

    local_domain = Rails.application.config.activitypub.domain

    if domain.casecmp?(local_domain)
      # このサーバのアカウントも、他サーバのアカウントと同じく id(ap_id。/users/名前)にする。保存した本文のリンクを
      # ap_id で引き直して、メンションした相手を知るため(ActivityPubContentProcessor#linked_mention_actors など)
      "#{Rails.application.config.activitypub.base_url}/users/#{ERB::Util.url_encode(safe_username)}"
    else
      # リモートユーザの場合、Actorレコードから正しいURLを取得を試行
      actor = Actor.find_handle(safe_username, safe_domain)
      if actor&.ap_id.present?
        # ap_idがhttp/httpsプロトコルであることを検証（javascript:等のXSS防止）
        actor_url = actor.ap_id
        return '#' unless actor_url.start_with?('https://', 'http://')

        actor_url
      else
        # Actorレコードがない場合は、多くのサーバの id の形(/users/名前)にする
        "https://#{ERB::Util.url_encode(safe_domain)}/users/#{ERB::Util.url_encode(safe_username)}"
      end
    end
  end

  def mask_protocol(url)
    # https://をマスクして表示
    return url unless url.start_with?('https://')

    url.delete_prefix('https://')
  end

  # リモートサーバからの複雑なメンション構造をMastodon標準のh-card形式に正規化する
  # 参考: https://docs.joinmastodon.org/spec/microformats/#h-card
  # 対象は次の2つの形。どちらも <a href class="h-card u-url mention"><span class="p-nickname">@username</span></a> にする
  # - @がspanの外: <span class="h-card"><a href="URL" class="u-url mention">@<span>username</span></a></span>
  # - @がspanの中: <span class="h-card" translate="no"><a class="u-url mention" href="URL"><span>@username</span></a></span>
  def rewrite_mention_cards(fragment)
    changed = false

    fragment.css('span[class="h-card"]').each do |card|
      link = sole_element_child(card, 'a')
      username = link && link['href'].present? && mention_card_username(card, link)
      next unless username

      card.replace(Nokogiri::HTML5.fragment(mention_card_markup(link['href'], username)).children)
      changed = true
    end

    changed
  end

  def mention_card_username(card, link)
    children = significant_children(link)
    name_span = children.last
    return unless name_span&.element? && name_span.name == 'span' && name_span.attribute_nodes.empty?
    return unless name_span.children.any? && name_span.children.all?(&:text?)

    name = name_span.content
    if children.size == 1
      name.delete_prefix('@') if name.start_with?('@') && name.length > 1
    elsif children.size == 2 && children.first.text? && children.first.content.strip == '@' && card.attribute_nodes.size == 1
      name
    end
  end

  def mention_card_markup(href, username)
    %(<a href="#{CGI.escapeHTML(href)}" class="h-card u-url mention"><span class="p-nickname">@#{CGI.escapeHTML(username)}</span></a>)
  end

  # 空白だけのテキストを除いた子ノード
  def significant_children(node)
    node.children.reject { |child| child.text? && child.content.strip.empty? }
  end

  def sole_element_child(node, name)
    children = significant_children(node)
    children.first if children.size == 1 && children.first.element? && children.first.name == name
  end

  # ActivityPub実装（Mastodon等）が送信する分割されたURLリンクを修正
  # 例: <a href="URL"><span class="invisible">https://www.</span><span class="ellipsis">example.com/path</span><span class="invisible">...</span></a>
  # invisibleスパンを削除し、ellipsisスパンの内容を表示テキストとして使用
  def rewrite_split_url_links(fragment)
    changed = false

    fragment.css('a[href]').each do |link|
      hidden = link.css('span[class="invisible"]').select { |span| span.children.all?(&:text?) }
      shortened = link.css('span[class="ellipsis"]').select { |span| span.children.all?(&:text?) }
      next if hidden.empty? && shortened.empty?

      hidden.each(&:remove)
      shortened.each { |span| span.replace(span.children) }
      if link.inner_html.strip.empty?
        # 表示する部分が残らなければ、リンク先のURLを表示する
        link.content = mask_protocol(link['href'])
      elsif shortened.any?
        # 省略されていることを示すため...を付ける
        link.add_child(link.document.create_text_node('...'))
      end
      changed = true
    end

    changed
  end
end
