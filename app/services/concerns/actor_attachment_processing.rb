# frozen_string_literal: true

module ActorAttachmentProcessing
  extend ActiveSupport::Concern

  # &, <, > の符号位置。HTMLの構造を変えないよう、数値文字参照のまま残す
  STRUCTURAL_CODE_POINTS = [0x26, 0x3C, 0x3E].freeze
  SURROGATE_CODE_POINTS = (0xD800..0xDFFF)
  MAX_CODE_POINT = 0x10FFFF

  private

  # ActivityPubデータからdisplay_nameをデコードして取得
  def decode_actor_display_name(actor_data)
    name = actor_data['name']
    return name if name.blank?

    CGI.unescapeHTML(name)
  end

  # ActivityPubデータからnote(summary)をデコードして取得
  # noteはHTMLを含むため、HTML構造を壊さないデコードを行う
  def decode_actor_note(actor_data)
    summary = actor_data['summary']
    return summary if summary.blank?

    decode_html_entities(summary)
  end

  # attachment は配列でも、1つのオブジェクトでもよい(Mastodonの property_values と同じ)。
  # name か value が文字列でない項目は読まない(Mastodonも、そういう項目をプロフィールに出さない)
  def extract_fields_from_attachments(actor_data)
    Array.wrap(actor_data['attachment']).filter_map do |attachment|
      next unless attachment.is_a?(Hash) && attachment['type'] == 'PropertyValue'
      next unless attachment['name'].is_a?(String) && attachment['value'].is_a?(String)

      {
        name: decode_field_text(attachment['name']),
        value: decode_field_text(attachment['value'])
      }
    end
  end

  # フィールドのテキストをデコード（HTMLを含む可能性あり）
  def decode_field_text(text)
    return text if text.blank?

    if text.include?('<')
      decode_html_entities(text)
    else
      CGI.unescapeHTML(text)
    end
  end

  # ActivityPubのfeaturedフィールドからURLを抽出
  # bsky.brid.gy等はオブジェクトをインラインで返すため、Hashの場合はidを取得
  def extract_featured_url(featured)
    case featured
    when String then featured
    when Hash then featured['id']
    end
  end

  # HTMLコンテンツ内のエンティティをデコード（構造文字 <, >, & は保持）
  def decode_html_entities(text)
    return text if text.blank?

    result = text.gsub(/&#(\d+);/) { decode_numeric_reference(::Regexp.last_match(1).to_i, ::Regexp.last_match(0)) }
    result = result.gsub(/&#x([0-9a-fA-F]+);/i) do
      decode_numeric_reference(::Regexp.last_match(1).to_i(16), ::Regexp.last_match(0))
    end

    result.gsub('&apos;', "'")
          .gsub('&nbsp;', ' ')
          .gsub('&quot;', '"')
  end

  # 数値文字参照を文字にする。構造文字と、文字にできない符号位置(NUL・サロゲート・Unicodeの範囲外)は、
  # 参照のまま残す(文字にすると、不正なUTF-8やNULを含む文字列になる)
  def decode_numeric_reference(code, reference)
    return reference if STRUCTURAL_CODE_POINTS.include?(code)
    return reference if code.zero? || SURROGATE_CODE_POINTS.cover?(code) || code > MAX_CODE_POINT

    [code].pack('U')
  end
end
