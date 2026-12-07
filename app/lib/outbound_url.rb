# frozen_string_literal: true

# 他サーバのURLを、要求に使える形へ整える(MastodonのRequest#normalize_preserving_url_encodings と同じ)
module OutboundUrl
  # クエリの中で、エンコードされたまま残す文字。URLの署名を確かめるCDNは、
  # %2C を「,」に戻したURLを別のURLとして断る
  PRESERVED_QUERY_CHARACTERS = '+,'
  # クエリの1組(key=value)の中で、エンコードせずに置ける文字。組の区切り(& と ;)は除く
  QUERY_PAIR_CHARACTERS = Addressable::URI::CharacterClasses::QUERY.sub('\\&', '').sub('\\;', '').freeze

  module_function

  # reference を base を基準に絶対URLにして、正規化する
  def join(base, reference)
    normalize(Addressable::URI.join(base.to_s, reference.to_s))
  end

  # ホストの小文字化・パスの整理・ASCII以外の文字のエンコードをする。
  # クエリの %2B・%2C は、元のURLのとおりに残す
  def normalize(url)
    original = Addressable::URI.parse(url)
    normalized = original.normalize
    return normalized if original.query.nil?

    query = original.query.split('&', -1).map do |pair|
      Addressable::URI.normalize_component(pair, QUERY_PAIR_CHARACTERS, PRESERVED_QUERY_CHARACTERS)
    end.join('&')
    normalized.query = query.presence
    normalized
  end
end
