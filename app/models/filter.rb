# frozen_string_literal: true

class Filter < ApplicationRecord
  belongs_to :actor
  has_many :filter_keywords, dependent: :destroy
  has_many :filter_statuses, dependent: :destroy

  # キーワードは、idのあるものを変え、_destroyが真のものを消し、idの無いものを足す。フィルタと一緒に
  # 1つのトランザクションで保存する(MastodonのCustomFilterの accepts_nested_attributes_for :keywords と同じ)
  accepts_nested_attributes_for :filter_keywords, reject_if: :all_blank, allow_destroy: true

  array_field :context

  # 名前の長さの上限。Mastodonは256字(CustomFilter::TITLE_LENGTH_LIMIT)。その2倍
  TITLE_LENGTH_LIMIT = 512

  validates :title, presence: true, length: { maximum: TITLE_LENGTH_LIMIT }
  validates :context, presence: true
  # 一覧から外すのは hide だけ。warn と blur は一致を filtered で伝え、どう見せるかはクライアントが決める
  # (MastodonのCustomFilterの action と同じ3つ)
  validates :filter_action, inclusion: { in: %w[warn blur hide] }
  validate :keywords_must_be_unique

  scope :active, -> { where('expires_at IS NULL OR expires_at > ?', Time.current) }
  scope :recent, -> { order(updated_at: :desc) }

  def expired?
    expires_at.present? && expires_at <= Time.current
  end

  def add_keyword!(keyword, whole_word: false)
    filter_keywords.find_or_create_by!(keyword: keyword, whole_word: whole_word)
  end

  private

  # 同じキーワードを2つ持たない。保存の前に、今のキーワードと送られた変更を合わせて確かめる
  # (消すものは数えないので、1回の更新で消して同じものを足すこともできる)
  def keywords_must_be_unique
    keywords = filter_keywords.reject(&:marked_for_destruction?).map(&:keyword)
    errors.add(:base, 'Keyword has already been taken') if keywords.uniq.size < keywords.size
  end
end
