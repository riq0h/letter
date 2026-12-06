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
  end
end
