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
  ].freeze

  validates :config_key, presence: true, inclusion: { in: ALLOWED_KEYS }
  validates :value, presence: true
  validates :config_key, uniqueness: true

  # 未設定のときの値。画面・API・NodeInfo・設定画面は、どれも get を通してこの値を使う
  DEFAULTS = {
    'background_color' => '#fdfbfb',
    # タイムラインAPIのlimit下限(認証ユーザのみ)。Moshidon等limit=20固定の
    # クライアントでも1回の読み込み件数をこの値まで引き上げる。0で無効
    'timeline_limit_floor' => '0',
    # 受信したリモートメディアのキャッシュ(R2)を保持する日数。過ぎたものはCacheCleanupJobが削除し、
    # 以後は元サーバのURLで表示する。Mastodonの`tootctl media remove`既定(7日)よりやや寛容に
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
    'failed_job_retention_days' => '0'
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

  # 外部データソースからの設定移行
  def self.import_from_hash(data_hash)
    return false unless data_hash.is_a?(Hash)

    begin
      transaction do
        data_hash.each do |key, value|
          next unless ALLOWED_KEYS.include?(key.to_s)

          set(key, value)
        end
      end

      Rails.logger.info 'Successfully imported instance configuration'
      true
    rescue StandardError => e
      Rails.logger.error "Failed to import instance config: #{e.message}"
      false
    end
  end

  APPLICATION_NAME = 'letter'
  APPLICATION_VERSION = '0.1'
  REPOSITORY_URL = 'https://github.com/riq0h/letter'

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
end
