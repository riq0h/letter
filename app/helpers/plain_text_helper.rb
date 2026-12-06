# frozen_string_literal: true

module PlainTextHelper
  # HTMLの本文を、タグも実体参照も含まない1行の文字列にする。段落と改行は空白にする。
  # 返すのはエスケープしていない文字列なので、出力する側(ERB・Builder)のエスケープが1回だけ掛かる
  def html_to_plain_text(html)
    spaced = html.to_s.gsub(/<br\s*\/?>|<\/p>/i, ' ')
    CGI.unescapeHTML(strip_tags(spaced).to_str).squish
  end
end
