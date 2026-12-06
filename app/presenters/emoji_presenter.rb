# frozen_string_literal: true

# 絵文字表示ロジックを専門的に扱うPresenter
# HTML生成とコード処理を分離
class EmojiPresenter
  include ActionView::Helpers::TagHelper

  EMOJI_REGEX = CustomEmoji::SCAN_RE
  # Misskey系のドメイン修飾形 :name@host: (他サーバの絵文字参照。送信側がtagを付けないことがある)。
  # 表示専用: (name, host)がキャッシュに実在する時だけ置換し、未知の絵文字の取得や送信側の扱いは変えない
  QUALIFIED_EMOJI_REGEX = /:(#{CustomEmoji::SHORTCODE_RE_FRAGMENT})@([A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+):/o
  RENDER_REGEX = /#{QUALIFIED_EMOJI_REGEX}|#{EMOJI_REGEX}/o
  # HTMLで置き換えるテキスト。リンクの省略表示で隠している部分(span.invisible)は除く(Mastodonと同じ)
  # 断片の直下にあるテキスト(タグに囲まれていない部分)も対象にするので、descendant-or-self でたどる
  TEXT_NODES_XPATH = 'descendant-or-self::text()' \
                     "[not(ancestor::span[contains(concat(' ', normalize-space(@class), ' '), ' invisible ')])]"

  def initialize(text, domain: nil)
    @text = text.to_s
    @domain = domain
    @resolved_emojis = {}
    @remote_emojis = {}
  end

  # 絵文字をHTMLに変換
  # HTMLの入力では、テキストの部分だけを置き換える(Mastodonと同じ)。属性値の中の
  # :shortcode: を<img>に置き換えると、属性が途中で閉じて別の属性を書き込めてしまうため
  def to_html
    return @text unless @text.match?(RENDER_REGEX)

    preload_emojis
    @text.include?('<') ? replace_in_text_nodes : replace_in_plain_text
  end

  # ショートコードを抽出（プレーンテキストの:shortcode:と<img alt=":shortcode:">の両方に対応）
  def extract_shortcodes
    raw_shortcodes.map(&:downcase).uniq
  end

  # 大文字小文字を保持したまま抽出する。Mastodon系クライアントは本文中の
  # :ShortCode: と API の emojis 配列内 shortcode を大文字小文字を区別して照合するため、
  # API出力では本文に現れた通りの表記を保持しないと絵文字化されない。
  # （DB保存値はdowncaseで統一しているため、URL解決はdowncaseキーで行う）
  def extract_raw_shortcodes
    raw_shortcodes.uniq
  end

  # 使用されている絵文字のリストを取得
  def used_emojis
    # ドメイン修飾形は表示専用のため対象外(送信するtagに載せない)
    shortcodes = extract_shortcodes.reject { |c| c.include?('@') }
    return [] if shortcodes.empty?

    # 優先順: 投稿者/アカウントのドメイン → ローカル → 他ドメイン(同名絵文字は多数のサーバに存在するため
    # 先頭一致で選ぶと別サーバの版、さらにはリモートの人の名前にローカル版が出てしまう)
    domain_emojis = @domain.present? ? CustomEmoji.enabled.remote.where(shortcode: shortcodes, domain: @domain).to_a : []
    remaining = shortcodes - domain_emojis.map(&:shortcode)
    local_emojis = remaining.any? ? CustomEmoji.enabled.visible.where(shortcode: remaining, domain: nil).to_a : []
    remaining -= local_emojis.map(&:shortcode)

    (domain_emojis + local_emojis + other_domain_emojis(remaining)).uniq(&:shortcode)
  end

  # クラスメソッド
  class << self
    # テキストを絵文字HTML付きで表示
    def present_with_emojis(text, domain: nil)
      new(text, domain: domain).to_html
    end

    # テキストから絵文字のリストを抽出（ドメイン指定可能）
    def extract_emojis_from(text, domain: nil)
      new(text, domain: domain).used_emojis
    end

    # "name@host"形式のトークンを[name, host](小文字)に分解。修飾形でなければnil
    def split_qualified(token)
      name, host = token.to_s.downcase.split('@', 2)
      host.present? && name.present? ? [name, host] : nil
    end

    # ショートコードのみを抽出
    def extract_shortcodes_from(text)
      new(text).extract_shortcodes
    end

    # 大文字小文字を保持したショートコードを抽出（API emojis配列用）
    def extract_raw_shortcodes_from(text)
      new(text).extract_raw_shortcodes
    end
  end

  private

  # :shortcode: 形式と <img alt=":shortcode:"> の両方からショートコードを収集（表記そのまま）
  def raw_shortcodes
    shortcodes = @text.scan(EMOJI_REGEX).flatten
    # ドメイン修飾形は "name@host" トークンとして扱う
    shortcodes += @text.scan(QUALIFIED_EMOJI_REGEX).map { |name, host| "#{name}@#{host}" }
    # <img>タグのalt属性からも抽出（リモートサーバが事前レンダリング済みの場合）
    shortcodes + @text.scan(/<img[^>]*alt=":([^"]+):"[^>]*>/i).flatten
  end

  # 投稿者/アカウントのドメインにもローカルにも無いショートコードの、他ドメインの絵文字。同名の絵文字は
  # 多数のサーバにあるので、全サーバ分を読まず、ショートコードごとに最も古い1件だけを読む(APIの先読みと同じ)
  def other_domain_emojis(shortcodes, scope = CustomEmoji.all)
    return [] if shortcodes.empty?

    ids = CustomEmoji.enabled.remote.where(shortcode: shortcodes).group(:shortcode).minimum(:id).values
    scope.where(id: ids).to_a
  end

  # 本文の :shortcode: の絵文字を、ショートコードごとに引かずにまとめて読む(画像の添付まで)。
  # 選ぶ順は find_emoji と同じ(指定ドメイン → ローカル → 他ドメイン)
  def preload_emojis
    codes = @text.scan(EMOJI_REGEX).flatten.map(&:downcase).uniq - @resolved_emojis.keys
    return if codes.empty?

    found = {}
    if @domain.present?
      found.merge!(CustomEmoji.enabled.remote.includes(image_attachment: :blob)
                              .where(shortcode: codes, domain: @domain).index_by(&:shortcode))
    end
    remaining = codes - found.keys
    if remaining.any?
      found.merge!(CustomEmoji.enabled.visible.includes(image_attachment: :blob)
                              .where(shortcode: remaining, domain: nil).index_by(&:shortcode))
    end
    remaining -= found.keys
    found.merge!(other_domain_emojis(remaining, CustomEmoji.includes(image_attachment: :blob)).index_by(&:shortcode))
    codes.each { |code| @resolved_emojis[code] = found[code] }
  end

  # 絵文字を検索（キャッシュ付き）
  def find_emoji(shortcode)
    key = shortcode.downcase
    return @resolved_emojis[key] if @resolved_emojis.key?(key)

    # 優先順は used_emojis と同じ: 指定ドメイン → ローカル → 他ドメイン
    @resolved_emojis[key] =
      (@domain.present? && CustomEmoji.enabled.remote.find_by(shortcode: key, domain: @domain)) ||
      CustomEmoji.enabled.visible.find_by(shortcode: key, domain: nil) ||
      other_domain_emojis([key]).first
  end

  # ドメイン修飾形: 指定ドメインの絵文字のみ(他ドメインへのフォールバックはしない)
  def find_qualified_emoji(name, host)
    key = "#{name.downcase}@#{host.downcase}"
    return @remote_emojis[key] if @remote_emojis.key?(key)

    @remote_emojis[key] = CustomEmoji.enabled.remote.find_by(shortcode: name.downcase, domain: host.downcase)
  end

  # タグを含まない文字列: 置き換えた<img>の属性値はtag.imgがエスケープする
  def replace_in_plain_text
    @text.gsub(RENDER_REGEX) do |match|
      attributes = emoji_image_attributes(Regexp.last_match)
      attributes ? tag.img(**attributes) : match
    end
  end

  # HTML: 解析してテキストノードだけを置き換える。置き換えが無ければ入力をそのまま返す
  def replace_in_text_nodes
    fragment = Nokogiri::HTML5.fragment(@text)
    replaced = false

    fragment.xpath(TEXT_NODES_XPATH).each do |node|
      nodes = emojify_text_node(node)
      next unless nodes

      nodes.each { |new_node| node.add_previous_sibling(new_node) }
      node.remove
      replaced = true
    end

    replaced ? fragment.to_html : @text
  end

  # テキストノードを、文字列と絵文字画像の並びに分ける。置き換える絵文字が無ければnil
  def emojify_text_node(node)
    content = node.content
    document = node.document
    nodes = []
    last = 0

    content.scan(RENDER_REGEX) do
      match = Regexp.last_match
      attributes = emoji_image_attributes(match)
      next unless attributes

      nodes << document.create_text_node(content[last...match.begin(0)]) if match.begin(0) > last
      nodes << document.create_element('img', attributes)
      last = match.end(0)
    end
    return if nodes.empty?

    nodes << document.create_text_node(content[last..]) if last < content.length
    nodes
  end

  # 置き換える<img>の属性。絵文字が見つからないか、画像のURLを表示できなければnil
  def emoji_image_attributes(match)
    emoji = match[2] ? find_qualified_emoji(match[1], match[2]) : find_emoji(match[3])
    return unless emoji

    url = emoji.image_url
    return unless displayable_image_url?(url)

    # 表示契機: 未キャッシュのリモート絵文字ならローカル取り込みを予約
    emoji.request_remote_image_cache if emoji.respond_to?(:request_remote_image_cache)
    alt_text = ":#{emoji.shortcode}:"

    # referrerpolicy=no-referrer: 直リンク時にリモートCDNのReferer型ホットリンク保護を避ける
    { src: url, alt: alt_text, title: alt_text, class: 'custom-emoji', style: emoji_inline_style,
      draggable: 'false', referrerpolicy: 'no-referrer' }
  end

  # 画像として出すのは、受信時と同じ条件を満たすURLか、自サーバのパスだけ。
  # 受信時の確認を通っていない値が保存されていても、ここで止める
  def displayable_image_url?(url)
    return false unless url.is_a?(String)
    return !url.match?(CustomEmoji::UNSAFE_URL_CHARACTERS) if url.match?(/\A\/(?!\/)/)

    CustomEmoji.valid_remote_image_url?(url)
  end

  # 絵文字用のインラインスタイル
  def emoji_inline_style
    'width: 1.2em; height: 1.2em; display: inline-block; ' \
      'vertical-align: text-bottom; object-fit: contain;'
  end
end
