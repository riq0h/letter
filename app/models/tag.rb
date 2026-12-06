# frozen_string_literal: true

class Tag < ApplicationRecord
  # ハッシュタグの規則。組み立てはMastodon(v5.0.0)のTagと同じにする。
  # 名前は単語の文字と区切り文字からなり、区切り文字は先頭と末尾に置けない。数字だけの名前(#123)はタグにしない。
  # letterでは'-'も区切り文字に加え、「#foo-bar」を1つのタグにする(Mastodonの区切り文字に'-'は無い)。
  # '-'は文字クラスの中で範囲の記号にならないよう、\を付けて書く
  HASHTAG_SEPARATORS = "_\u00B7\u30FB\u200c\\-"
  HASHTAG_FIRST_SEQUENCE_CHUNK_ONE = "[[:word:]_][[:word:]#{HASHTAG_SEPARATORS}]*[[:alpha:]#{HASHTAG_SEPARATORS}]".freeze
  HASHTAG_FIRST_SEQUENCE_CHUNK_TWO = "[[:word:]#{HASHTAG_SEPARATORS}]*[[:word:]_]".freeze
  HASHTAG_FIRST_SEQUENCE = "(#{HASHTAG_FIRST_SEQUENCE_CHUNK_ONE}#{HASHTAG_FIRST_SEQUENCE_CHUNK_TWO})".freeze
  HASHTAG_LAST_SEQUENCE = '([[:word:]_]*[[:alpha:]][[:word:]_]*)'
  HASHTAG_NAME_PAT = "#{HASHTAG_FIRST_SEQUENCE}|#{HASHTAG_LAST_SEQUENCE}".freeze

  # 直前が行頭か空白(全角スペースを含む)の#・＃だけをハッシュタグにする。
  # URLの#断片(page#section)や「issue#12」「C#で」、実体参照(&#39;)の#はタグにならない
  HASHTAG_RE = /(?<=^|[[:space:]])[#＃](#{HASHTAG_NAME_PAT})/
  HASHTAG_NAME_RE = /\A(#{HASHTAG_NAME_PAT})\z/i
  HASHTAG_INVALID_CHARS_RE = /[^[:alnum:]\u0E47-\u0E4E#{HASHTAG_SEPARATORS}]/

  has_many :object_tags, dependent: :destroy
  has_many :objects, through: :object_tags, class_name: 'ActivityPubObject'
  has_many :usage_histories, class_name: 'TagUsageHistory', dependent: :destroy

  # 名前は検証の前に小文字にそろえる(normalize_name)ので、そのまま比べる。一意索引(name)を使って探せる
  validates :name, presence: true, uniqueness: true, length: { maximum: 100 }
  validates :name, format: { with: HASHTAG_NAME_RE }

  before_validation :normalize_name

  scope :trending, -> { where(trending: true) }
  scope :popular, -> { order(usage_count: :desc) }
  scope :recent, -> { order(updated_at: :desc) }

  # MastodonのHashtagNormalizerと同じく、全角・半角をそろえて小文字にし、タグに使えない文字を落とす
  # (アクセント記号を外してASCIIにそろえる処理はしない)
  def self.normalize(name)
    strip_invalid_chars(name.to_s.unicode_normalize(:nfkc).downcase)
  end

  # クライアントが送った名前のタグ(MastodonのTag.find_normalizedにあたる)。保存のときと同じく小文字にそろえた
  # だけの名前で探し、無ければ正規化した名前で探す。今の規則より前に作られたタグには、使えない文字を含む名前がある
  def self.find_normalized(name)
    lowercased = name.to_s.unicode_normalize(:nfkc).strip.downcase
    normalized = normalize(name)
    find_by(name: lowercased) || (find_by(name: normalized) if normalized != lowercased)
  end

  # 正規化した名前で探すか作り、元の表記はdisplay_nameに残す。
  # 正規化してもタグの名前にならないとき(数字だけ・空など)や、保存できなかったときはnilを返す
  def self.find_or_create_by_display_name(original_name)
    normalized = normalize(original_name)
    return nil unless HASHTAG_NAME_RE.match?(normalized)

    tag = find_or_create_by(name: normalized)
    return nil unless tag.persisted?

    display_name = strip_invalid_chars(original_name.to_s)
    new_display_name = tag.display_name.blank? && display_name != normalized && normalize(display_name) == normalized
    tag.update_column(:display_name, display_name) if new_display_name
    tag
  end

  # Mastodonでは'-'もタグに使えない文字として落ちる。letterは名前の途中の'-'だけを残すので、端の'-'は落とす
  def self.strip_invalid_chars(name)
    name.gsub(HASHTAG_INVALID_CHARS_RE, '').gsub(/\A-+|-+\z/, '')
  end
  private_class_method :strip_invalid_chars

  def to_param
    name
  end

  # APIで返す名前。投稿に書かれた表記(display_name。大文字や全角を残したもの)があればそれ、
  # 無ければ正規化した名前(Mastodonの Tag#display_name と同じ)
  def displayed_name
    display_name.presence || name
  end

  # このサーバのハッシュタグのページ。名前はURLに使える形にする(本文のタグのリンク・連合の href と同じ)
  def url
    "#{Rails.application.config.activitypub.base_url}/tags/#{ERB::Util.url_encode(name)}"
  end

  def increment_usage!
    self.class.update_counters(id, usage_count: 1)
    touch
  end

  def decrement_usage!
    self.class.where(id: id).where('usage_count > 0').update_all('usage_count = usage_count - 1')
  end

  private

  def normalize_name
    self.name = name.unicode_normalize(:nfkc).strip.downcase if name.present?
  end
end
