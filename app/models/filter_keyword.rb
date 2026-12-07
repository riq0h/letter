# frozen_string_literal: true

class FilterKeyword < ApplicationRecord
  belongs_to :filter

  # 指定が無ければ単語として一致させる(Mastodonの custom_filter_keywords.whole_word の既定と同じ)
  attribute :whole_word, :boolean, default: true

  # 語の長さの上限。Mastodonは512字(CustomFilterKeyword::KEYWORD_LENGTH_LIMIT)。その2倍
  KEYWORD_LENGTH_LIMIT = 1024

  # 同じフィルタに同じキーワードを2つ持たないことは、Filterが保存の前に確かめる(データベースの一意索引もある)
  validates :keyword, presence: true, length: { maximum: KEYWORD_LENGTH_LIMIT }
  validates :whole_word, inclusion: { in: [true, false] }

  scope :whole_word, -> { where(whole_word: true) }
  scope :partial, -> { where(whole_word: false) }
end
