# frozen_string_literal: true

require 'nokogiri'

class OgpFetcher
  include SsrfProtection

  # HTMLは先頭のここまでを読んで解析する(Mastodonの truncated_body の1MBの2倍)
  MAX_BODY_SIZE = 2.megabytes
  TIMEOUT = 10

  def self.fetch(url)
    new.fetch(url)
  end

  def fetch(url)
    return nil unless valid_url?(url)

    response = ssrf_safe_get(url, timeout: TIMEOUT, headers: { 'User-Agent' => InstanceConfig.user_agent(:web) },
                                  max_body_size: MAX_BODY_SIZE, truncate: true)
    return nil unless response&.success?
    # 途中で切れた本文は、名乗った文字コードとして不正なバイトを含みうる。文字として調べずに長さだけを見る
    return nil if response.body.to_s.empty?

    parse_ogp(response.body, url)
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

  def parse_ogp(html, url)
    doc = Nokogiri::HTML(html)

    {
      title: extract_title(doc),
      description: extract_description(doc),
      image: extract_image(doc, url),
      url: url,
      site_name: extract_site_name(doc),
      preview_type: extract_type(doc)
    }.compact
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

    resolved = Addressable::URI.join(base_url, image_url).normalize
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
