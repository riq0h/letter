# frozen_string_literal: true

# 投稿の言語のコードを扱う。
# 他サーバの投稿の言語は、Mastodon(ActivityPub::Parser::StatusParser#language)と同じく、contentMap・nameMap・
# summaryMap の順に空でないHashを探し、その最初のキーを使う。どれも無ければ nil にする(本文から推測はしない)
module ActivityPubLanguage
  LANGUAGE_MAPS = %w[contentMap nameMap summaryMap].freeze

  # Mastodonが扱う言語のコードのうち、地域の付いたもの(中国語の地域別と広東語)。キーの大文字・小文字は
  # この書き方にそろえる
  REGIONAL_CODES = %w[zh-CN zh-HK zh-TW zh-YUE].index_by(&:downcase).freeze

  # クライアントが選んだ言語として受け付ける形(言語のタグ。ja、en、zh-TW、sr-Latn-RS など)
  CLIENT_TAG_FORMAT = /\A[a-z]{2,3}(-[A-Za-z0-9]{1,8}){0,3}\z/

  module_function

  def of(object_data)
    return nil unless object_data.is_a?(Hash)

    map = LANGUAGE_MAPS.lazy.map { |key| object_data[key] }.find { |value| value.is_a?(Hash) && value.any? }
    normalize(map&.keys&.first)
  end

  # Mastodonの NORMALIZED_LOCALE_NAMES と同じく、知っている言語のコードは決まった書き方にし、ほかはそのまま使う。
  # 2・3文字の言語のコードは小文字にする(Mastodonは、知らない2・3文字のコードなら大文字もそのまま残す)
  def normalize(code)
    code = code.to_s
    return nil if code.empty?

    REGIONAL_CODES.fetch(code.downcase) { code.match?(/\A[a-z]{2,3}\z/i) ? code.downcase : code }
  end

  # クライアントが選んだ言語を正規化して返す。言語のタグに見えなければ nil にし、呼び出し側が既定の言語や
  # 今の言語を使う(どんな文字列でも、送る文書の contentMap のキーにしてしまわないため)
  def from_client(value)
    code = normalize(value.to_s.strip)
    code if code&.match?(CLIENT_TAG_FORMAT)
  end
end
