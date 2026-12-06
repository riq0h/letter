# frozen_string_literal: true

module ActivityPub
  class HtmlStripper
    # 改行にする要素(段落の終わりと改行)
    NEWLINE_TAGS_RE = /(<br\s*\/?>|<\/p>)+/i
    # 中身ごと捨てる要素(表示しないもの)
    REMOVED_ELEMENTS_XPATH = './/iframe|.//math|.//noembed|.//noframes|.//noscript|.//plaintext|.//script|.//style|' \
                             './/svg|.//xmp'

    # HTMLの本文をプレーンテキストにする。段落の境と改行は改行にし、実体参照は文字に戻す
    # (Mastodonの PlainTextFormatter と同じ)。タグに見える文字も、本文に書かれた文字ならそのまま残す
    def self.strip(html_content)
      return '' if html_content.blank?

      fragment = Nokogiri::HTML5.fragment(html_content.to_s.gsub(NEWLINE_TAGS_RE) { |match| "#{match}\n" })
      fragment.xpath(REMOVED_ELEMENTS_XPATH).remove
      fragment.text.strip
    end

    # HTMLの安全性チェック（Loofahベースのサニタイズ）
    def self.sanitize(html_content)
      return '' if html_content.blank?

      sanitizer = Rails::HTML5::SafeListSanitizer.new
      sanitizer.sanitize(
        html_content,
        tags: %w[p br a span em strong b i u del blockquote pre code ul ol li h1 h2 h3 h4 h5 h6 div],
        attributes: %w[href class rel target translate]
      )
    end

    # メンション抽出
    def self.extract_mentions(html_content)
      return [] if html_content.blank?

      mentions = []

      # @username@domain パターン
      html_content.scan(/@(\w+)@([\w.-]+)/) do |username, domain|
        mentions << "#{username}@#{domain}"
      end

      # <a href="..." class="mention">@username</a> パターン
      mention_pattern = /<a[^>]+href=["']([^"']+)["'][^>]*class=["'][^"']*mention[^"']*["'][^>]*>@(\w+)<\/a>/i
      html_content.scan(mention_pattern) do |href, username|
        mentions << { href: href, username: username }
      end

      mentions.uniq
    end
  end
end
