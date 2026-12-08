# frozen_string_literal: true

# インスタンス設定をデータベースで管理するモデル
class InstanceConfig < ApplicationRecord
  # 設定のキー制限（セキュリティ対策）
  ALLOWED_KEYS = %w[
    instance_name
    instance_description
    instance_contact_email
    instance_maintainer
    blog_footer
    background_color
    timeline_limit_floor
    media_cache_retention_days
    content_cache_retention_days
    link_preview_retention_days
    tag_history_retention_days
    failed_job_retention_days
    interaction_client_url
  ].freeze

  validates :config_key, presence: true, inclusion: { in: ALLOWED_KEYS }
  validates :value, presence: true
  validates :config_key, uniqueness: true
  before_validation :normalize_interaction_client_url, if: -> { config_key == 'interaction_client_url' }
  validate :interaction_client_url_usable, if: -> { config_key == 'interaction_client_url' }

  # 未設定のときの値。画面・API・NodeInfo・設定画面は、どれも get を通してこの値を使う
  DEFAULTS = {
    'background_color' => '#fdfbfb',
    # タイムラインAPIのlimit下限(認証ユーザのみ)。Moshidon等limit=20固定の
    # クライアントでも1回の読み込み件数をこの値まで引き上げる。0で無効
    'timeline_limit_floor' => '0',
    # 受信したリモートメディアのキャッシュ(R2)を保持する日数。過ぎたものはCacheCleanupJobが削除し、
    # 以後は元サーバのURLで表示する。Mastodonの`tootctl media remove`既定(7日)よりやや寛容に。
    # このサーバのアカウントがやり取りした投稿のメディアは、日数を過ぎても消さない
    'media_cache_retention_days' => '14',
    # 古いデータを残す日数。0(既定)なら消さない。日数を設定したものだけ、定期処理が消す
    # (Mastodonの content_cache_retention_period と同じく、設定するまで何も消さない)。
    # 他サーバの投稿のうち、こちらの操作と関係の無いもの(RemoteStatusCleanupJob)
    'content_cache_retention_days' => '0',
    # 表示にも取得にも使われなくなったリンクプレビュー(RetentionCleanupJob)
    'link_preview_retention_days' => '0',
    # ハッシュタグの日ごとの利用数(RetentionCleanupJob)
    'tag_history_retention_days' => '0',
    # 失敗したジョブの記録(RetentionCleanupJob)
    'failed_job_retention_days' => '0',
    # 他サーバのページの「フォロー」「ブースト」などから来た人を送るクライアント(Phanpy)のURL。
    # /authorize_interaction が、ここで開く(AuthorizeInteractionsController)
    'interaction_client_url' => 'https://phanpy.social'
  }.freeze

  # 名前・説明・連絡先・管理者・フッターの未設定のときの値は、設定ファイルの値
  # (config/initializers/activitypub.rb。連絡先と管理者は環境変数 CONTACT_EMAIL・MAINTAINER_NAME)
  CONFIG_FILE_DEFAULTS = {
    'instance_name' => :instance_name,
    'instance_description' => :instance_description,
    'instance_contact_email' => :instance_contact_email,
    'instance_maintainer' => :instance_maintainer,
    'blog_footer' => :blog_footer
  }.freeze

  MEDIA_CACHE_RETENTION_RANGE = (1..365)

  # クライアントのURLの形: http(s)://ホスト(:ポート)(/パス)
  CLIENT_URL_FORMAT = /\Ahttps?:\/\/[a-z0-9]([a-z0-9.-]*[a-z0-9])?(:\d{1,5})?(\/[a-z0-9._~%\/-]*)?\z/i

  # 保持期間の設定ごとの下限(日)。これより短い値は下限まで延ばし、入力の誤りで最近のデータまで消さない。
  # リンクプレビューは取得から14日は消さない(Mastodonの tootctl preview_cards remove の説明と同じ)。
  # ハッシュタグの利用数は、APIが返す7日分を残す
  RETENTION_MINIMUM_DAYS = {
    'content_cache_retention_days' => 14,
    'link_preview_retention_days' => 14,
    'tag_history_retention_days' => 7,
    'failed_job_retention_days' => 1
  }.freeze

  # 保持期間の設定を期間で返す。0・未設定・数でない値なら nil(消さない)
  def self.retention_period(key)
    minimum = RETENTION_MINIMUM_DAYS.fetch(key.to_s)
    days = Integer(get(key).to_s, 10, exception: false)
    return nil unless days&.positive?

    [days, minimum].max.days
  end

  # リモートメディアキャッシュの保持期間(不正値は範囲内に丸める)
  def self.media_cache_retention_period
    days = get('media_cache_retention_days').to_i
    days = DEFAULTS['media_cache_retention_days'].to_i unless days.positive?
    days.clamp(MEDIA_CACHE_RETENTION_RANGE).days
  end

  # /authorize_interaction の転送先にするクライアントのURL(末尾の / は除く)。
  # 保存した値が使えない形なら、未設定のときの値
  def self.interaction_client_url
    url = get('interaction_client_url').to_s.strip
    url = DEFAULTS['interaction_client_url'] unless client_url?(url)
    url.sub(/\/+\z/, '')
  end

  # クライアントのURLとして使えるか。http(s)で、ホスト(とポート、パス)だけのもの。
  # 後ろに「/#/<開くURL>」を付けて転送先にするので、?以降・#以降・ユーザ情報があるものは受け付けない
  def self.client_url?(value)
    value.to_s.strip.match?(CLIENT_URL_FORMAT)
  end

  # 設定画面に入れたクライアントのURLを、保存する形にする。前後の空白と、
  # Phanpyを開いたアドレス欄からそのまま貼ったときに付く末尾の「#」「#/」と「/」を除く
  def self.normalize_client_url(value)
    value.to_s.strip.sub(/\/*#\/?\z/, '').sub(/\/+\z/, '')
  end

  # 設定値。保存した値が無ければ、未設定のときの値(default_value)
  def self.get(key)
    Rails.cache.fetch("instance_config:#{key}", expires_in: 1.hour) do
      find_by(config_key: key)&.value
    end.presence || default_value(key)
  end

  def self.default_value(key)
    config_name = CONFIG_FILE_DEFAULTS[key.to_s]
    config_name ? Rails.application.config.public_send(config_name).to_s : DEFAULTS[key.to_s]
  end

  # 設定値を設定するクラスメソッド。空の値は、記録を消して既定値に戻す
  def self.set(key, value)
    return false unless ALLOWED_KEYS.include?(key.to_s)

    saved = if value.to_s.strip.empty?
              where(config_key: key.to_s).destroy_all
              true
            else
              config = find_or_initialize_by(config_key: key.to_s)
              config.value = value.to_s
              config.save
            end
    Rails.cache.delete("instance_config:#{key}") if saved
    saved
  end

  # 全設定をハッシュで取得
  def self.all_as_hash
    Rails.cache.fetch('instance_config:all', expires_in: 1.hour) do
      pluck(:config_key, :value).to_h
    end
  end

  # 複数設定を一括更新。保存できない値が1つでもあれば、どれも変えずに false を返す
  def self.bulk_update(config_hash)
    saved = true
    transaction do
      config_hash.each do |key, value|
        next unless ALLOWED_KEYS.include?(key.to_s)
        next if set(key, value)

        saved = false
        raise ActiveRecord::Rollback
      end
    end

    # キャッシュクリア
    clear_all_cache
    saved
  end

  # キャッシュクリア
  def self.clear_all_cache
    ALLOWED_KEYS.each do |key|
      Rails.cache.delete("instance_config:#{key}")
    end
    Rails.cache.delete('instance_config:all')
    Rails.cache.delete('api:v1:instance')
    Rails.cache.delete('api:v2:instance')
    # NodeInfoの文書にもインスタンス名・説明などを載せている(NodeinfoController)
    Rails.cache.delete('nodeinfo:2.0')
    Rails.cache.delete('nodeinfo:2.1')
  end

  APPLICATION_NAME = 'letter'
  APPLICATION_VERSION = '1.0'
  REPOSITORY_URL = 'https://github.com/riq0h/letter'

  # クライアントに名乗るMastodonの版。クライアントはこの版で機能を出し分けるので、名乗るのは「この版までの
  # 機能を、持っているか、壊れない形で断る」版
  MASTODON_COMPATIBLE_VERSION = '5.0.0'
  # 上の版の Mastodon の API の版(/api/v2/instance の api_versions.mastodon)。版を変えるときはこれも変える
  MASTODON_API_VERSION = 12

  # /api/v1/instance と /api/v2/instance の version。semver の build metadata(「+」の後ろ)に letter の名前と版を
  # 入れる(Mastodonの Mastodon::Version.to_s が MASTODON_VERSION_METADATA を付けるのと同じ形)。空白や括弧を
  # 入れると、版を semver として読むクライアント(Phanpy の compare-versions など)が読めず、版で出し分ける
  # 機能がすべて無効になる
  def self.api_version_string
    "#{MASTODON_COMPATIBLE_VERSION}+#{APPLICATION_NAME}.#{APPLICATION_VERSION}"
  end

  # 他のサーバへのリクエストに付けるUser-Agent。Mastodonと同じく、ソフトウェアの名前と版に、
  # このサーバのURLを添える(相手のサーバの管理者が、どこからのアクセスかを見分けられる)。
  # :web は、ブラウザ以外を断るCDNから画像などを取るためのブラウザ風のもの
  def self.user_agent(context = :default)
    if context == :web
      "Mozilla/5.0 (compatible; #{APPLICATION_NAME}; +#{REPOSITORY_URL})"
    else
      "#{APPLICATION_NAME}/#{APPLICATION_VERSION} (+#{Rails.application.config.activitypub.base_url}/)"
    end
  end

  private

  def normalize_interaction_client_url
    self.value = self.class.normalize_client_url(value)
  end

  def interaction_client_url_usable
    errors.add(:value, :invalid) unless self.class.client_url?(value)
  end
end
