# frozen_string_literal: true

class FilterKeyword < ApplicationRecord
  belongs_to :filter

  # 指定が無ければ単語として一致させる(Mastodonの custom_filter_keywords.whole_word の既定と同じ)
  attribute :whole_word, :boolean, default: true

  # 同じフィルタに同じキーワードを2つ持たないことは、Filterが保存の前に確かめる(データベースの一意索引もある)
  validates :keyword, presence: true, length: { maximum: 200 }
  validates :whole_word, inclusion: { in: [true, false] }

  scope :whole_word, -> { where(whole_word: true) }
  scope :partial, -> { where(whole_word: false) }
end
