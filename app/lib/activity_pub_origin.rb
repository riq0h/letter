# frozen_string_literal: true

# ActivityPubの識別子(URI)の出所を照合するための小さなヘルパ。
# 他サーバの名義をかたる文書を取り込まないよう、Mastodonと同じく
# 「文書のid・作者・取得元が同じホストか」で判定する。
module ActivityPubOrigin
  module_function

  # 値がURI文字列ならそのまま、{ 'id' => ... } ならそのidを、配列なら先頭要素について返す
  def value_or_id(value)
    case value
    when String then value
    when Hash then value['id'].is_a?(String) ? value['id'] : nil
    when Array then value_or_id(value.first)
    end
  end

  def host_of(uri)
    return nil unless uri.is_a?(String)

    parsed = URI.parse(uri)
    # http(s)以外の識別子は、どのホストとも一致させない(Mastodonの unsupported_uri_scheme? と同じ)
    return nil unless %w[http https].include?(parsed.scheme&.downcase)

    parsed.host&.downcase
  rescue URI::InvalidURIError
    nil
  end

  # ActivityPubの url の値(文字列、Linkオブジェクト、それらの配列)から、http(s)のURLを1つ取り出す
  # (Mastodonの url_to_href と同じ取り出し方)。http(s)のURLが無ければnil
  def http_url(value)
    case value
    when Array then value.lazy.filter_map { |item| http_url(item) }.first
    when Hash then http_url(value['href'])
    when String
      scheme = Addressable::URI.parse(value).scheme&.downcase
      value if %w[http https].include?(scheme)
    end
  rescue Addressable::URI::InvalidURIError
    nil
  end

  # 2つのURIのホストが一致するか(どちらかが解釈できなければ不一致)
  def same_host?(uri_a, uri_b)
    host_a = host_of(uri_a)
    host_a.present? && host_a == host_of(uri_b)
  end

  # 取り直した文書が、その id の投稿を作者本人が出したものか(消された投稿の Tombstone は使わない)
  def authored_document?(data, id:, author:)
    data.is_a?(Hash) && data['id'] == id && data['type'] != 'Tombstone' && value_or_id(data['attributedTo']) == author
  end
end
