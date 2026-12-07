# frozen_string_literal: true

# APIで返すHTMLを許可リストに絞る。他サーバのHTMLは生のまま保存しているので、出力するときに無害化する。
# Mastodon互換のクライアントは無害化済みのHTMLが届く前提で、受け取ったHTMLをそのままDOMに入れる。
# 許可リストはMastodonのSanitize::Config::MASTODON_STRICTにそろえている
class StrictHtmlSanitizer
  ELEMENTS = %w[p br span a del s pre blockquote code b strong u i em ul ol li ruby rt rp].freeze
  ATTRIBUTES = {
    'a' => %w[href rel class translate],
    'span' => %w[class translate],
    'p' => %w[class],
    'ol' => %w[start reversed],
    'li' => %w[value]
  }.freeze
  GLOBAL_ATTRIBUTES = %w[lang].freeze

  # 中身ごと取り除く要素。それ以外の許可していない要素は、タグだけを外して中身を残す。
  # 数式(math)は、文字にできる注釈が無いものだけがここで取り除かれる
  REMOVED_WITH_CONTENT = %w[iframe math noembed noframes noscript plaintext script style svg xmp].freeze
  MATH_TAG_PATTERN = /<math/i
  TEX_ENCODING = 'application/x-tex'
  PLAIN_TEXT_ENCODING = 'text/plain'
  # タグを外すときに、前後の文がつながらないよう空白を入れる要素
  SPACED_WHEN_REMOVED = %w[address article aside dd div dl dt footer header hgroup hr nav section].freeze
  HEADINGS = %w[h1 h2 h3 h4 h5 h6].freeze

  # マイクロフォーマットと、クライアントが表示に使うclassだけを残す
  CLASS_PATTERN = /\A(?:(?:h|p|u|dt|e)-[A-Za-z0-9_-]+|mention|hashtag|ellipsis|invisible|quote-inline)\z/
  # リンクとして残すスキーム(MastodonのSanitize::Config::LINK_PROTOCOLSと同じ)。http(s)は // の付くものだけ
  LINK_SCHEMES = %w[http https dat dweb ipfs ipns ssb gopher xmpp magnet gemini].freeze
  HREF_PATTERN = /\A(?:https?:\/\/|(?:#{(LINK_SCHEMES - %w[http https]).join('|')}):)[^\s<>[:cntrl:]]+\z/i
  KEPT_REL_VALUES = %w[tag me].freeze
  LANG_PATTERN = /\A[A-Za-z0-9-]{1,35}\z/
  INTEGER_PATTERN = /\A-?\d{1,9}\z/
  # カスタム絵文字の画像。クライアントはemojis配列を使って描くので、本文にはショートコードで渡す
  EMOJI_ALT_PATTERN = /\A:[^\s:]+:\z/

  class << self
    def sanitize(html)
      return '' if html.blank?

      fragment(html).to_html
    rescue ArgumentError => e
      # 入れ子が深すぎるなど、解析できないHTMLは文字として返す
      Rails.logger.warn "Escaped unparsable HTML: #{e.message}"
      CGI.escapeHTML(html.to_s)
    end

    # 無害化した木を返す。続けて木を加工する呼び出し元が、解析を1回で済ませるために使う
    def fragment(html)
      source = html.to_s
      fragment = Nokogiri::HTML5.fragment(source)
      # 数式の要素は、タグとして書かれたHTMLからしかできない。数式の無い本文では、数式を探すために木をたどらない
      replace_math(fragment) if source.match?(MATH_TAG_PATTERN)
      # 子を先に処理する順でたどるので、タグを外した要素の中身は処理済みになっている
      fragment.traverse { |node| scrub(node) unless node.equal?(fragment) }
      fragment
    end

    private

    # 数式(MathML)は表示できないので、添えられた注釈を文字にして残す(FEP-dc88。MastodonのMATH_TRANSFORMERと同じ)。
    # TeXの注釈は「$…$」(display="block" の数式は「$$…$$」)、TeXが無くプレーンテキストの注釈があればその文字にする。
    # 中身の要素を外す前の形で見るので、木をたどる前に置き換える。数式の中の数式は、外側と一緒に置き換わるか取り除かれる
    def replace_math(fragment)
      outermost_maths(fragment).each do |math|
        text = math_text(math)
        math.replace(math.document.create_text_node(text)) if text
      end
    end

    # いちばん外側の数式を集める。上から降りて、数式に当たったらその中へは降りないので、木の大きさに比例する時間で済む
    def outermost_maths(fragment)
      maths = []
      stack = fragment.element_children.to_a.reverse
      until stack.empty?
        node = stack.pop
        if node.name == 'math'
          maths << node
        else
          stack.concat(node.element_children.to_a.reverse)
        end
      end
      maths
    end

    # 数式の代わりに出す文字。<math> の最初の子が <semantics> で、その直下に注釈があるときだけ返す
    def math_text(math)
      semantics = math.element_children.first
      return unless semantics&.name == 'semantics'

      tex = math_annotation(semantics, TEX_ENCODING)
      return math_annotation(semantics, PLAIN_TEXT_ENCODING)&.text unless tex

      delimiter = math['display'] == 'block' ? '$$' : '$'
      "#{delimiter}#{tex.text}#{delimiter}"
    end

    def math_annotation(semantics, encoding)
      semantics.children.find { |node| node.name == 'annotation' && node['encoding'] == encoding }
    end

    def scrub(node)
      return if node.text?
      return node.remove unless node.element?

      name = node.name.downcase
      if REMOVED_WITH_CONTENT.include?(name)
        node.remove
      elsif name == 'img'
        replace_image(node)
      elsif HEADINGS.include?(name)
        replace_heading(node)
      elsif ELEMENTS.exclude?(name)
        unwrap(node, spaced: SPACED_WHEN_REMOVED.include?(name))
      elsif name == 'a'
        scrub_link(node)
      else
        scrub_attributes(node, name)
      end
    end

    def replace_image(node)
      alt = node['alt'].to_s
      return node.remove unless alt.match?(EMOJI_ALT_PATTERN)

      node.replace(node.document.create_text_node(alt))
    end

    # 見出しは太字の段落にする(Mastodonと同じ)
    def replace_heading(node)
      node.name = 'strong'
      scrub_attributes(node, 'strong')
      paragraph = node.document.create_element('p')
      node.replace(paragraph)
      paragraph.add_child(node)
    end

    def unwrap(node, spaced:)
      node.add_previous_sibling(node.document.create_text_node(' ')) if spaced
      node.children.each { |child| node.add_previous_sibling(child) }
      node.add_previous_sibling(node.document.create_text_node(' ')) if spaced
      node.remove
    end

    # リンク先を使えないリンクは、表示していた文字だけを残す(Mastodonと同じ)
    def scrub_link(node)
      href = node['href'].to_s.strip
      return node.replace(node.document.create_text_node(node.text)) unless href.match?(HREF_PATTERN)

      rel = (node['rel'].to_s.split & KEPT_REL_VALUES) + %w[nofollow noopener]
      scrub_attributes(node, 'a')
      node['href'] = href
      node['rel'] = rel.join(' ')
      node['target'] = '_blank'
    end

    def scrub_attributes(node, name)
      allowed = ATTRIBUTES.fetch(name, []) + GLOBAL_ATTRIBUTES

      node.attribute_nodes.each do |attribute|
        value = attribute.namespace.nil? && allowed.include?(attribute.name) ? scrubbed_value(attribute.name, attribute.value) : nil
        if value.nil?
          attribute.remove
        else
          attribute.value = value
        end
      end
    end

    # 残す属性の値。属性ごと取り除くならnil
    def scrubbed_value(attribute_name, value)
      case attribute_name
      when 'class' then value.split.grep(CLASS_PATTERN).join(' ').presence
      when 'translate' then value if value == 'no'
      when 'lang' then value if value.match?(LANG_PATTERN)
      when 'start', 'value' then value if value.match?(INTEGER_PATTERN)
      when 'reversed' then ''
      else value
      end
    end
  end
end
