# frozen_string_literal: true

class CustomEmoji < ApplicationRecord
  include RemoteLocalHelper

  # ショートコード検出用正規表現（EmojiFormatterから参照）。
  # Misskeyは1文字の絵文字名(:a: など)も使うため1文字から認める(Mastodonは2文字以上)。
  # 画像に置き換えるのは実在する絵文字だけなので、本文中の「a:b:c」のような文字列は変わらない
  SHORTCODE_RE_FRAGMENT = '[a-zA-Z0-9_-]+'
  SCAN_RE = /:(#{SHORTCODE_RE_FRAGMENT}):/o

  # ショートコード長の上限。Misskey等は長いショートコード(35文字超)を使うため
  # 従来の30では正当なリモート絵文字が保存できなかった。ローカル/リモートで
  # 上限を分けると、リモート絵文字をローカルにコピーする際(RemoteEmojiCopyService)に
  # ローカル上限で弾かれてしまうため、単一の上限に統一する。
  SHORTCODE_MIN_LENGTH = 1
  SHORTCODE_MAX_LENGTH = 100

  # 画像のURLとして受け付けない文字(引用符・山括弧・バックスラッシュ・バッククォート・制御文字)。
  # ファイル名の空白をそのまま送るサーバがあり、ブラウザは空白を含むURLも読み込めるので、空白は受け付ける
  UNSAFE_URL_CHARACTERS = /["'<>\\`\x00-\x1F\x7F]/

  # GET /api/v1/custom_emojis の応答のキャッシュ。載せるのはこのサーバの絵文字だけなので、消すのもその変更のときだけ
  API_CACHE_KEY = 'api:v1:custom_emojis'

  # 他サーバの絵文字の画像を取り込めなかったときに、次に試すまでの間
  IMAGE_CACHE_RETRY_INTERVAL = 12.hours
  # 元の画像が相手のサーバから消えていたときは、長く空ける。届いた投稿で画像のURLが変われば、すぐに取り込み直す
  IMAGE_GONE_RETRY_INTERVAL = 2.days

  # バリデーション
  validates :shortcode, presence: true, format: { with: /\A[a-zA-Z0-9_-]+\z/ }
  # ショートコードは検証の前に小文字にそろえる(normalize_shortcode)ので、そのまま比べる。
  # 比べ方をデータベースの一意索引(shortcode, domain)と同じにし、索引を使って探す
  validates :shortcode, uniqueness: { scope: :domain }
  validates :image_url, presence: true, if: -> { remote? }
  validate :remote_image_url_format, if: -> { remote? && self[:image_url].present? && will_save_change_to_image_url? }

  # スコープ
  scope :local, -> { where(domain: nil) }
  scope :remote, -> { where.not(domain: nil) }
  scope :enabled, -> { where(disabled: false) }
  scope :visible, -> { where(visible_in_picker: true) }
  scope :alphabetical, -> { order(:shortcode) }
  scope :by_domain, ->(domain) { where(domain: domain) }

  # ファイルアップロード
  has_one_attached :image

  # カスタムアップロードメソッド（フォルダ構造対応）
  # folder: 自前アップロード/ローカルコピーは 'emoji'、リモート画像のキャッシュは 'cache'
  def attach_image_with_folder(io:, filename:, content_type:, folder: 'emoji')
    if ENV['S3_ENABLED'] == 'true'
      # S3の場合、キーに folder/ プレフィックスを付ける
      custom_key = "#{folder}/#{SecureRandom.hex(16)}"
      blob = ActiveStorage::Blob.create_and_upload!(
        io: io,
        filename: filename,
        content_type: content_type,
        service_name: :cloudflare_r2,
        key: custom_key
      )
      image.attach(blob)
    else
      # ローカルの場合は通常通り
      image.attach(io: io, filename: filename, content_type: content_type)
    end
  end

  # バリデーション
  validate :shortcode_length
  validate :image_presence

  # コールバック
  before_validation :normalize_shortcode
  after_create :update_cache
  after_update :update_cache
  after_destroy :update_cache
  # 新規に受信したリモート絵文字は表示前に先読みでR2へ取り込む(初回表示時の直リンク破損窓を防ぐ)。
  # コミット後に発火させないと、ジョブがコミット前に走りレコードを見つけられない。
  after_create_commit :request_remote_image_cache, unless: :skip_image_prefetch

  # サーバの絵文字の一覧からまとめて記録するとき true(RemoteEmojiDiscoveryService)。画像は先読みせず、
  # 表示するとき(request_remote_image_cache)に取り込む
  attr_accessor :skip_image_prefetch

  # メソッド
  def local?
    domain.nil?
  end

  def url
    # ローカル絵文字も、ローカルキャッシュ済みのリモート絵文字も添付(R2)から配信する。
    # 未キャッシュのリモート絵文字のみ直リンクし、表示契機でローカル取り込みを予約する。
    # (直リンクはリモートCDNのホットリンク保護=Referer拒否で壊れることがあるため)
    attached_image_url || (self[:image_url] if remote?)
  end

  # 添付した画像のURL。添付が無いとき、添付を保存している途中でまだURLを作れないときはnil
  def attached_image_url
    return nil unless image.attached?

    # Cloudflare R2のカスタムドメインを使用
    if ENV['S3_ENABLED'] == 'true' && ENV['S3_ALIAS_HOST'].present?
      "https://#{ENV.fetch('S3_ALIAS_HOST', nil)}/#{image.blob.key}"
    elsif image.blob.persisted?
      Rails.application.routes.url_helpers.url_for(image)
    end
  end

  def image_url
    url
  end

  def static_url
    # ローカル絵文字の場合は同じURL、リモートの場合は静的版のURLがあれば使用
    image_url
  end

  # Mastodon API準拠のJSON表現
  def to_activitypub
    # 表示契機。未キャッシュのリモート絵文字ならローカル取り込み(R2)を予約する
    request_remote_image_cache
    {
      id: id,
      shortcode: shortcode,
      url: image_url,
      static_url: static_url,
      visible_in_picker: visible_in_picker,
      category: category_id
    }
  end

  # 表示時に呼ばれ、未キャッシュのリモート絵文字画像をR2へ取り込むジョブを予約する。
  # (url自体は副作用を持たせない。image_presenceバリデーション等からも呼ばれるため)
  # IMAGE_CACHE_RETRY_INTERVAL に1回だけ(unless_exist)＆同一インスタンス1回だけに制限。
  def request_remote_image_cache
    return if @remote_image_cache_requested
    return unless remote? && !image.attached?

    @remote_image_cache_requested = true
    return if self[:image_url].blank? || !persisted?
    return unless Rails.cache.write(image_cache_request_key, true, expires_in: IMAGE_CACHE_RETRY_INTERVAL, unless_exist: true)

    CacheRemoteEmojiJob.perform_later(id)
  rescue StandardError => e
    Rails.logger.debug { "Remote emoji cache enqueue skipped for #{id}: #{e.message}" }
  end

  # 元の画像が相手のサーバから消えていたとき(404・410)に、次に取り込みを試すまでの間を空ける
  def defer_remote_image_cache
    Rails.cache.write(image_cache_request_key, true, expires_in: IMAGE_GONE_RETRY_INTERVAL)
  end

  # 他サーバから届いた画像のURLを保存する。保存してあるURLと同じなら何もしない。
  # 変わっていれば、取り込み済みの前の画像を外して、新しい画像の取り込みを予約する
  # (MastodonもURLが変わった絵文字の画像を取り直す)。
  # 添付はここで外し、ファイルだけを後で消す。予約した取り込みが、前の画像を添付済みと見ないようにする。
  # skip_image_prefetch のとき(サーバの絵文字の一覧から記録するとき)は、画像を取り込んでいなかった絵文字の
  # 取り込みを予約せず、表示するときに任せる
  def update_remote_image_url!(new_url, **attributes)
    return unless remote?
    return if self[:image_url] == new_url

    had_image = image.attached?
    update!(image_url: new_url, **attributes)
    detach_cached_image
    Rails.cache.delete(image_cache_request_key)
    @remote_image_cache_requested = false
    request_remote_image_cache if had_image || !skip_image_prefetch
  end

  private

  def detach_cached_image
    return unless image.attached?

    blob = image.blob
    image.detach
    blob.purge_later
  end

  def image_cache_request_key
    "emoji_img_cache:#{id}"
  end

  def normalize_shortcode
    self.shortcode = shortcode.to_s.downcase.strip
  end

  def shortcode_length
    return if shortcode.blank?
    return if shortcode.length.between?(SHORTCODE_MIN_LENGTH, SHORTCODE_MAX_LENGTH)

    errors.add(:shortcode, "must be between #{SHORTCODE_MIN_LENGTH} and #{SHORTCODE_MAX_LENGTH} characters")
  end

  def image_presence
    return if remote? && image_url.present?
    return if local? && image.attached?

    errors.add(:image, 'must be present')
  end

  # image_url は url を返すよう上書きしているので、保存する値そのものを確かめる
  def remote_image_url_format
    errors.add(:image_url, :invalid) unless self.class.valid_remote_image_url?(self[:image_url])
  end

  # 他サーバの絵文字は一覧に載らないので、受信のたびに一覧のキャッシュを作り直さない
  def update_cache
    self.class.clear_list_cache if local?
  end

  class << self
    # APIの絵文字の一覧(/api/v1/custom_emojis)のキャッシュを消す
    def clear_list_cache
      Rails.cache.delete(API_CACHE_KEY)
    end

    # 他サーバの絵文字の画像として受け付けるURL: ホストのあるhttp(s)のURL(Mastodonと同じ)。
    # UNSAFE_URL_CHARACTERS を含むものは受け付けない
    def valid_remote_image_url?(url)
      return false unless url.is_a?(String)
      return false if url.match?(UNSAFE_URL_CHARACTERS)

      parsed = Addressable::URI.parse(url)
      %w[http https].include?(parsed.scheme&.downcase) && parsed.host.present?
    rescue Addressable::URI::InvalidURIError
      false
    end

    def search(query)
      return none if query.blank?

      where('shortcode LIKE ?', "%#{sanitize_sql_like(query)}%")
        .enabled
        .alphabetical
        .limit(20)
    end

    def by_shortcodes(shortcodes)
      where(shortcode: shortcodes, domain: nil)
        .enabled
    end

    def from_text(text)
      return {} if text.blank?

      shortcodes = text.scan(SCAN_RE).flatten.uniq

      return {} if shortcodes.empty?

      emojis = by_shortcodes(shortcodes)
      emojis.index_by(&:shortcode)
    end
  end
end
