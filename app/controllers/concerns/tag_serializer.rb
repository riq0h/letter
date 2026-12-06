# frozen_string_literal: true

# ハッシュタグ(Mastodon APIの Tag)。トレンド・フォロー中のタグ・注目のタグの候補・検索・タグのAPIで同じ形にする
# (Mastodonの REST::TagSerializer と同じ)。名前は投稿に書かれた表記、URLは名前をエンコードしたもの。
# following は、渡されたときだけ付ける
module TagSerializer
  extend ActiveSupport::Concern
  include HashtagHistoryBuilder

  private

  def serialized_tag(tag, include_history: true, following: nil)
    result = {
      id: tag.id.to_s,
      name: tag.displayed_name,
      url: tag.url,
      history: include_history ? build_hashtag_history(tag) : []
    }
    result[:following] = following unless following.nil?
    result
  end
end
