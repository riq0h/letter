# frozen_string_literal: true

# 他サーバの投稿のうち、Note・Question以外の種類(ブログの記事や動画など)を、題名とリンクを
# 本文にした投稿として取り込むための変換(MastodonのActivityPub::Parser::StatusParser#processed_text
# と同じ形)。保存する種類はNoteにそろえ、元の文書は raw_data に残る
module RemoteObjectConversion
  SUPPORTED_TYPES = %w[Note Question].freeze
  CONVERTED_TYPES = %w[Image Audio Video Article Page Event].freeze

  module_function

  def supported?(type)
    Array.wrap(type).intersect?(SUPPORTED_TYPES)
  end

  def converted?(type)
    !supported?(type) && Array.wrap(type).intersect?(CONVERTED_TYPES)
  end

  # 投稿として取り込める種類か(MastodonのActivityPub::Activity#unsupported_object_type? の逆)
  def acceptable?(type)
    supported?(type) || converted?(type)
  end

  # 保存する object_type
  def stored_type(object_data)
    Array.wrap(object_data['type']).include?('Question') ? 'Question' : 'Note'
  end

  # 保存する本文。変換する種類は、題名(太字の段落)・概要・元のページへのリンクを並べる
  def content(object_data)
    return object_data['content'] || '' unless converted?(object_data['type'])

    [title_html(object_data), summary_html(object_data), link_html(object_data)].compact.join("\n\n")
  end

  # 保存する閲覧注意の文。変換する種類の summary は概要なので、本文に入れて閲覧注意にはしない
  def summary(object_data)
    converted?(object_data['type']) ? nil : object_data['summary']
  end

  # url の値(文字列、Linkオブジェクト、それらの配列)から、人が開くページのURLを1つ取り出す。
  # 配列ならHTMLのページを指すものを優先する(動画のサーバは、ファイルのURLも並べて送ってくる)
  def page_url(value)
    html_link = Array.wrap(value).find { |item| item.is_a?(Hash) && html_link?(item) }
    ActivityPubOrigin.http_url(html_link) || ActivityPubOrigin.http_url(value)
  end

  def html_link?(link)
    (link['mediaType'].presence || link['mimeType'].presence || 'text/html') == 'text/html'
  end

  def title_html(object_data)
    title = text_or_first_of_map(object_data, 'name')
    "<p><strong>#{ERB::Util.html_escape(title)}</strong></p>" if title.present?
  end

  # summary はHTMLなので、そのまま本文に入れる(表示するときに Note の本文と同じく無害化される)
  def summary_html(object_data)
    summary = text_or_first_of_map(object_data, 'summary')
    return if summary.blank?

    summary.include?('<') ? summary : "<p>#{summary}</p>"
  end

  def link_html(object_data)
    url = page_url(object_data['url']) || ActivityPubOrigin.http_url(object_data['id'])
    return if url.blank?

    escaped = ERB::Util.html_escape(url)
    %(<p><a href="#{escaped}" rel="nofollow noopener" target="_blank">#{escaped}</a></p>)
  end

  # name・summary の文字列。値は、文字列のほか、言語付きの文字列(rdf:langString)の { '@value' => ... } や、
  # それらの配列(先頭を使う)で届くことがある。無ければ nameMap・summaryMap の最初の値
  # (Mastodonの JsonLdHelper#first_lang_string と同じ)
  def text_or_first_of_map(object_data, key)
    value = object_data[key]
    value = value.first if value.is_a?(Array)
    value = value['@value'] if value.is_a?(Hash)
    return value if value.is_a?(String) && value.present?

    map = object_data["#{key}Map"]
    map.values.grep(String).first if map.is_a?(Hash)
  end
end
