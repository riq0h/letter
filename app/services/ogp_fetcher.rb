# frozen_string_literal: true

require 'nokogiri'

class OgpFetcher
  include SsrfProtection

  # HTMLは先頭のここまでを読んで解析する(Mastodonの truncated_body の1MBの2倍)
  MAX_BODY_SIZE = 2.megabytes
  TIMEOUT = 10
  # 作者を読むJSON-LDの種類(MastodonのLinkDetailsExtractor::StructuredData::SUPPORTED_TYPESと同じ)
  STRUCTURED_DATA_TYPES = %w[NewsArticle WebPage].freeze
  # JSON-LDをCDATAのコメントで囲むページがあるので、その行を除いてから読む(Mastodonと同じ)
  CDATA_JUNK_PATTERN = /^\s*(?:\/\*\s*<!\[CDATA\[\s*\*\/|\/\/\s*<!\[CDATA\[|\/\*\s*\]\]>\s*\*\/|\/\/\s*\]\]>)\s*$/
  AUTHOR_NAME_LIMIT = 255
  AUTHOR_URL_LIMIT = 2048
  # ページの作者のアカウントを示す meta の名前(Mastodon 4.3 以降が読む)
  CREATOR_META = 'fediverse:creator'

  def self.fetch(url)
    new.fetch(url)
  end

  def fetch(url)
    return nil unless valid_url?(url)

    response, final_url = ssrf_safe_get_with_url(url, timeout: TIMEOUT, headers: { 'User-Agent' => InstanceConfig.user_agent(:web) },
                                                      max_body_size: MAX_BODY_SIZE, truncate: true)
    return nil unless response&.success?
    # 途中で切れた本文は、名乗った文字コードとして不正なバイトを含みうる。文字として調べずに長さだけを見る
    return nil if response.body.to_s.empty?

    parse_ogp(response.body, url).merge(page_host: page_host(final_url))
  rescue StandardError => e
    Rails.logger.warn "OGP fetch failed for #{url}: #{e.message}"
    nil
  end

  private

  def valid_url?(url)
    uri = URI.parse(url)
    %w[http https].include?(uri.scheme) && uri.host.present?
  rescue URI::InvalidURIError
    false
  end

  # 作者は、ページから消えたら取り直したときに消えるよう、無くても nil で渡す。
  # creator(fediverse:creator が名乗るアカウント)と page_host は保存する列ではなく、作者のアカウントを決めるのに使う
  # (LinkPreview.fetch_or_create)
  def parse_ogp(html, url)
    doc = Nokogiri::HTML(html)
    author = structured_data_author(doc)

    {
      title: extract_title(doc),
      description: extract_description(doc),
      image: extract_image(doc, url),
      url: url,
      site_name: extract_site_name(doc),
      preview_type: extract_type(doc)
    }.compact.merge(author_name: extract_author_name(doc, author), author_url: extract_author_url(author, url),
                    creator: extract_creator(doc))
  end

  # ページの作者のアカウントの表記(<meta name="fediverse:creator" content="@user@domain">)。
  # name でも property でもよく、大文字小文字は区別しない。最初の1つだけを読み、その値が空なら作者なし
  # (Mastodonの LinkDetailsExtractor#author_account と同じ)
  def extract_creator(doc)
    meta = doc.css('meta').find do |element|
      element['name'].to_s.casecmp?(CREATOR_META) || element['property'].to_s.casecmp?(CREATOR_META)
    end
    meta&.[]('content').to_s.strip.presence
  end

  # 本文を返したページ(転送をたどった後)のホスト。小文字・Punycodeにする(Mastodonは canonical_url の
  # normalized_host。canonical_url は、このページと同じオリジンのものしか使わない)
  def page_host(final_url)
    Addressable::URI.parse(final_url.to_s).normalized_host.presence
  rescue Addressable::URI::InvalidURIError
    nil
  end

  # 作者の名前。JSON-LDの author の name、無ければ og:author・og:author:username(Mastodonの
  # LinkDetailsExtractor#author_name と同じ順)。名前が複数あれば「, 」でつなぐ
  def extract_author_name(doc, author)
    name = author['name']
    name = name.grep(String).join(', ') if name.is_a?(Array)
    name = CGI.unescapeHTML(name).strip.presence if name.is_a?(String)
    name = nil unless name.is_a?(String)
    name ||= meta_content(doc, 'meta[property="og:author"]', 'meta[name="og:author"]',
                          'meta[property="og:author:username"]', 'meta[name="og:author:username"]')
    name&.truncate(AUTHOR_NAME_LIMIT)
  end

  # 作者のページのURL(JSON-LDの author の url だけ。Mastodonと同じ)。相対のURLはページのURLを基準に解決し、
  # http(s)でないものと長すぎるものは使わない
  def extract_author_url(author, base_url)
    url = Array(author['url']).find { |item| item.is_a?(String) && item.strip.present? }
    return nil unless url

    resolved = OutboundUrl.join(base_url, url.strip)
    return nil unless %w[http https].include?(resolved.scheme) && resolved.host.present?

    resolved.to_s.length > AUTHOR_URL_LIMIT ? nil : resolved.to_s
  rescue Addressable::URI::InvalidURIError, TypeError
    nil
  end

  # 最初の、対応する種類のJSON-LDの author(Mastodonと同じく、読めないものと種類の違うものは飛ばす)。
  # author が配列なら最初の Hash(Mastodonの first_of_hash と同じ)、Hash が無ければ最初の文字列。
  # 名前だけの文字列なら、それを名前にする
  def structured_data_author(doc)
    doc.css('script[type="application/ld+json"]').each do |script|
      data = structured_data(script.content)
      next unless data

      author = data['author']
      if author.is_a?(Array)
        items = author.flatten
        author = items.find { |item| item.is_a?(Hash) } || items.find { |item| item.is_a?(String) }
      end
      return { 'name' => author } if author.is_a?(String)

      return author.is_a?(Hash) ? author : {}
    end
    {}
  end

  def structured_data(json_ld)
    json_ld = json_ld.to_s.gsub(CDATA_JUNK_PATTERN, '')
    return nil if json_ld.blank?

    roots = JSON.parse(json_ld)
    Array.wrap(roots).find { |obj| obj.is_a?(Hash) && STRUCTURED_DATA_TYPES.include?(obj['@type']) }
  rescue JSON::ParserError, EncodingError
    nil
  end

  # 候補を順に見て、空でない最初の値を使う(空のog:titleがあっても<title>へ進む)
  def extract_title(doc)
    title = meta_content(doc, 'meta[property="og:title"]', 'meta[name="twitter:title"]') ||
            doc.at_css('title')&.text&.strip.presence
    title&.truncate(255)
  end

  def extract_description(doc)
    meta_content(doc, 'meta[property="og:description"]', 'meta[name="twitter:description"]',
                 'meta[name="description"]')&.truncate(500)
  end

  # 画像のURL。相対のURLはページのURLを基準に解決し、http(s)でないものは使わない
  def extract_image(doc, base_url)
    image_url = meta_content(doc, 'meta[property="og:image"]', 'meta[name="twitter:image"]')
    return nil unless image_url

    resolved = OutboundUrl.join(base_url, image_url)
    %w[http https].include?(resolved.scheme) && resolved.host.present? ? resolved.to_s : nil
  rescue Addressable::URI::InvalidURIError, TypeError
    nil
  end

  def meta_content(doc, *selectors)
    selectors.each do |selector|
      content = doc.at_css(selector)&.[]('content').to_s.strip
      return content if content.present?
    end
    nil
  end

  def extract_site_name(doc)
    doc.at_css('meta[property="og:site_name"]')&.[]('content')
  end

  def extract_type(doc)
    doc.at_css('meta[property="og:type"]')&.[]('content') || 'website'
  end
end
