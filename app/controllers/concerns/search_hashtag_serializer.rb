# frozen_string_literal: true

# 検索の結果のハッシュタグ。ほかのAPIと同じ形(TagSerializer)で返す
module SearchHashtagSerializer
  include TagSerializer

  def serialized_hashtag(hashtag)
    serialized_tag(hashtag)
  end
end
