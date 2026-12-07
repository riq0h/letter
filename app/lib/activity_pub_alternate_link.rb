# frozen_string_literal: true

require 'nokogiri'

# Webページなどの応答が「同じものを表すActivityPubの文書」として示すURLを探す
# (MastodonのFetchResourceService#process_link_headers・process_html と同じ)。
# 対象は rel に alternate を含み、type が application/activity+json か、ActivityStreams の profile の付いた
# application/ld+json のリンク
module ActivityPubAlternateLink
  # Linkヘッダー(RFC 8288)の1件: <URL> と、それに続く ; 名前=値 の並び
  LINK_VALUE = /<([^>]*)>((?:\s*;\s*[^=;,\s]+(?:\s*=\s*(?:"(?:[^"\\]|\\.)*"|[^";,\s]*))?)*)/
  LINK_PARAMETER = /;\s*([^=;,\s]+)(?:\s*=\s*(?:"((?:[^"\\]|\\.)*)"|([^";,\s]*)))?/
  # ActivityPubの文書を示す<link>を含みうる本文か(含まなければHTMLとして解析しない)
  HTML_HINT = /activity\+json|activitystreams/i

  module_function

  # 示されたURLを、試す順(Linkヘッダー、HTMLの<link>)に重ねずに返す。相対のURLは base_url を基準に
  # 絶対URLにする。html にはHTMLの応答の本文を渡す(HTMLでなければnil)。見つからなければ空の配列。
  # 空白や制御文字(属性値の中の改行など)を含むものはURLではないので除く(ログにそのまま出さないためにも)
  def find_all(link_header:, html:, base_url:)
    [from_link_header(link_header), from_html(html)].filter_map do |href|
      href = href.to_s.dup.force_encoding(Encoding::UTF_8)
      absolute_url(href, base_url) if href.valid_encoding? && href.match?(/\A[^[:space:][:cntrl:]]+\z/)
    end.uniq
  end

  # ヘッダーの値は、文字コードを問わずバイト列として読む
  def from_link_header(value)
    value.to_s.b.scan(LINK_VALUE).each do |href, parameters|
      attributes = parameters.scan(LINK_PARAMETER).each_with_object({}) do |(name, quoted, token), found|
        found[name.downcase] ||= quoted ? quoted.gsub(/\\(.)/m, '\1') : token.to_s
      end
      return href.strip if activity_streams_alternate?(attributes['rel'], attributes['type'])
    end
    nil
  end

  def from_html(html)
    # 本文は、名乗った文字コードとして不正なバイトを含みうる。文字として調べずにバイト列として見る
    return nil unless html.to_s.b.match?(HTML_HINT)

    link = Nokogiri::HTML(html).css('link[rel][type][href]').find do |element|
      activity_streams_alternate?(element['rel'], element['type'])
    end
    link && link['href'].to_s.strip
  end

  def activity_streams_alternate?(rel, type)
    rel.to_s.downcase.split.include?('alternate') && ActivityPubContentType.acceptable?(type)
  end

  # 絶対URLはそのまま返す(文書のidと文字のとおりに比べるので、書き換えない)
  def absolute_url(href, base_url)
    return href if href.match?(/\Ahttps?:\/\//i)

    URI.join(base_url.to_s, href).to_s
  rescue URI::Error
    nil
  end
end
