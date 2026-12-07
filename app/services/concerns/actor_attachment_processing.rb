# frozen_string_literal: true

module ActorAttachmentProcessing
  extend ActiveSupport::Concern

  # &, <, > の符号位置。HTMLの構造を変えないよう、数値文字参照のまま残す
  STRUCTURAL_CODE_POINTS = [0x26, 0x3C, 0x3E].freeze
  SURROGATE_CODE_POINTS = (0xD800..0xDFFF)
  MAX_CODE_POINT = 0x10FFFF

  # 補足情報(プロフィール欄)の名前・内容の長さの上限。超えた分は切り詰める(項目もアカウントも断らない)。
  # Mastodonはどちらも2,047字(Account::Field::MAX_CHARACTERS_COMPAT)。内容は、利用者が5,000字まで
  # 入れられる実装(Mitra)のものも切らない長さにしている
  MAX_FIELD_NAME_LENGTH = 4_096
  MAX_FIELD_VALUE_LENGTH = 10_000
  # 切った内容を組み立て直すのは、タグ(<)がこの数までのものだけ。多すぎる内容は組み立て直さずに空にする
  # (組み立て直しは要素の数に比例して重く、受け取る要求の中で動くため)。ふつうの内容のタグは数十まで
  MAX_REBUILT_FIELD_TAGS = 500
  # 切り口に残った切れ端を捨てる文字参照の名前(HTMLの書き出しで使われるもの)。数値の参照(&#…)も捨てる
  CUT_REFERENCE_NAMES = %w[amp apos gt lt nbsp quot].freeze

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
  # 先に PropertyValue の先頭 limit 件を取り出し、読むのはその中だけにする(Mastodonと同じ順。
  # 項目がいくつ送られてきても、処理するのは limit 件まで)。
  # name か value が文字列でない項目は読まない(Mastodonも、そういう項目をプロフィールに出さない)
  def extract_fields_from_attachments(actor_data, limit:)
    property_values = Array.wrap(actor_data['attachment']).select do |attachment|
      attachment.is_a?(Hash) && attachment['type'] == 'PropertyValue'
    end

    property_values.first(limit).filter_map do |attachment|
      next unless attachment['name'].is_a?(String) && attachment['value'].is_a?(String)

      { name: field_name(attachment['name']), value: field_value(attachment['value']) }
    end
  end

  def field_name(text)
    decode_field_text(cut_field_text(text, MAX_FIELD_NAME_LENGTH))
  end

  # 内容はHTMLを含みうる。切ったHTMLは、切れたタグや閉じていない要素が残らないよう組み立て直す。
  # HTMLかどうかは、文字参照を戻す前の切った文字列で決める(decode_field_text と同じ)
  def field_value(text)
    cut = cut_field_text(text, MAX_FIELD_VALUE_LENGTH)
    value = decode_field_text(cut)
    return value unless text.length > MAX_FIELD_VALUE_LENGTH && cut.include?('<')
    return '' if cut.count('<') > MAX_REBUILT_FIELD_TAGS

    closed = TruncatedHtml.close(value, limit: MAX_FIELD_VALUE_LENGTH)
    # タグが1つも残らなければ、文字だけの内容として持つ(文字だけの内容は、文字参照にせずに保存している)
    closed.include?('<') ? closed : Nokogiri::HTML5.fragment(closed).text
  end

  # 上限の長さで切る(Mastodonの Account::Field#sanitize と同じく、受け取ったままの文字列を先頭から数える)。
  # 切り口に残った文字参照の切れ端(&am、&#12 など)は捨てる。それ以外の & で始まる末尾(Q&A など)は残す
  def cut_field_text(text, limit)
    return text if text.length <= limit

    cut = text.slice(0, limit)
    tail = cut[/&[#0-9A-Za-z]{0,8}\z/]
    tail && cut_reference?(tail) ? cut.delete_suffix(tail) : cut
  end

  def cut_reference?(tail)
    body = tail.delete_prefix('&')
    body.match?(/\A#(?:\d*|[xX]\h*)\z/) || CUT_REFERENCE_NAMES.any? { |name| name.start_with?(body) }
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
