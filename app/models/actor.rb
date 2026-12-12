# frozen_string_literal: true

class Actor < ApplicationRecord
  include ActorProfileSettings

  has_secure_password validations: false

  # アバター・ヘッダーの説明(代替テキスト)の長さの上限。Mastodonは150字(Account::Avatar::MAX_DESCRIPTION_LENGTH)。その2倍。
  # instance API の max_avatar_description_length・max_header_description_length もこの値を返す
  MAX_IMAGE_DESCRIPTION_LENGTH = 300

  attribute :settings, :json, default: -> { {} }

  # アソシエーション
  has_many :objects, dependent: :destroy, class_name: 'ActivityPubObject'
  has_many :activities, dependent: :destroy
  has_many :media_attachments, dependent: :destroy
  has_many :favourites, dependent: :destroy
  has_many :reblogs, dependent: :destroy
  has_many :mentions, dependent: :destroy
  has_many :bookmarks, dependent: :destroy
  has_many :featured_tags, dependent: :destroy
  has_many :followed_tags, dependent: :destroy
  has_many :quote_posts, dependent: :destroy
  # 他サーバの人のコレクションに載ることへの同意(載る側として・コレクションの持ち主として)
  has_many :feature_authorizations, dependent: :destroy
  has_many :received_feature_authorizations, class_name: 'FeatureAuthorization', foreign_key: :collection_owner_id,
                                             dependent: :destroy, inverse_of: :collection_owner
  # 他サーバの人のコレクションのうち、このサーバのアカウントが載っているもの(持ち主として)。同意を先に消す
  has_many :collections, foreign_key: :account_id, dependent: :destroy, inverse_of: :account
  has_many :markers, dependent: :destroy
  has_many :scheduled_statuses, dependent: :destroy
  has_many :poll_votes, dependent: :destroy
  has_many :pinned_statuses, dependent: :destroy
  has_many :lists, dependent: :destroy
  has_many :list_memberships, dependent: :destroy
  has_many :filters, dependent: :destroy
  has_many :web_push_subscriptions, dependent: :destroy
  has_many :notifications, dependent: :destroy, foreign_key: :account_id, inverse_of: :account
  has_many :sent_notifications, dependent: :destroy, foreign_key: :from_account_id, class_name: 'Notification', inverse_of: :from_account
  # 通知の受け取りの方針・絞り込んだ通知のリクエスト・受け入れた送り主(自分のものと、自分が送り主のもの)
  has_one :notification_policy, dependent: :delete, foreign_key: :account_id, inverse_of: :account
  has_many :notification_requests, dependent: :delete_all, foreign_key: :account_id, inverse_of: :account
  has_many :sent_notification_requests, dependent: :delete_all, foreign_key: :from_account_id,
                                        class_name: 'NotificationRequest', inverse_of: :from_account
  has_many :notification_permissions, dependent: :delete_all, foreign_key: :account_id, inverse_of: :account
  has_many :received_notification_permissions, dependent: :delete_all, foreign_key: :from_account_id,
                                               class_name: 'NotificationPermission', inverse_of: :from_account

  # Active Storage統合
  has_one_attached :avatar
  has_one_attached :header

  # カスタムアップロードメソッド（フォルダ構造対応）
  def attach_avatar_with_folder(io:, filename:, content_type:)
    ActorImageProcessor.new(self).attach_avatar_with_folder(io: io, filename: filename, content_type: content_type)
  end

  # フォロー関係
  has_many :follows, dependent: :destroy
  has_many :followed_actors, -> { where(follows: { accepted: true }) }, through: :follows, source: :target_actor
  has_many :following, -> { where(follows: { accepted: true }) }, through: :follows, source: :target_actor # followed_actorsのエイリアス
  has_many :reverse_follows, class_name: 'Follow', foreign_key: 'target_actor_id', dependent: :destroy, inverse_of: :target_actor
  has_many :followers, -> { where(follows: { accepted: true }) }, through: :reverse_follows, source: :actor

  # ブロック・ミュート関係
  has_many :blocks, dependent: :destroy
  has_many :blocked_actors, through: :blocks, source: :target_actor
  has_many :blocked_by, class_name: 'Block', foreign_key: :target_actor_id, dependent: :destroy, inverse_of: :target_actor

  has_many :mutes, dependent: :destroy
  has_many :muted_actors, -> { merge(Mute.active) }, through: :mutes, source: :target_actor
  has_many :muted_by, class_name: 'Mute', foreign_key: :target_actor_id, dependent: :destroy, inverse_of: :target_actor
  has_many :conversation_mutes, dependent: :delete_all
  # 既読にしたお知らせ
  has_many :announcement_dismissals, dependent: :delete_all

  # ドメインブロック
  has_many :domain_blocks, dependent: :destroy

  # アカウントメモ
  has_many :account_notes, dependent: :destroy
  has_many :account_notes_received, class_name: 'AccountNote', foreign_key: :target_actor_id, dependent: :destroy, inverse_of: :target_actor

  # 会話
  has_many :conversation_participants, dependent: :destroy
  has_many :conversations, through: :conversation_participants

  # OAuth 2.0関連
  # Doorkeeperの側にはresource_ownerの関連が無い(多態の所有者を使っていない)ため、逆向きの関連は指定しない
  has_many :access_grants,
           class_name: 'Doorkeeper::AccessGrant',
           foreign_key: :resource_owner_id,
           dependent: :delete_all,
           inverse_of: false

  has_many :access_tokens,
           class_name: 'Doorkeeper::AccessToken',
           foreign_key: :resource_owner_id,
           dependent: :delete_all,
           inverse_of: false

  # Web(/login)のログインの記録
  has_many :web_sessions, dependent: :delete_all

  # バリデーション
  validates :username, presence: true, format: { with: /\A[a-zA-Z0-9_.-]+\z/ }
  validates :ap_id, presence: true, uniqueness: true, if: -> { !local? || !new_record? }
  validates :inbox_url, presence: true, if: -> { !local? || !new_record? }
  # 他サーバのアカウントのoutboxは無くてもよい(リレーのアカウントなどは持たない。Mastodonも必須にしない)
  validates :outbox_url, presence: true, if: -> { local? && !new_record? }
  validates :public_key, presence: true, if: -> { !local? || !new_record? }
  validates :password, length: { minimum: 8 }, if: -> { local? && password.present? }
  validates :display_name, length: { maximum: 500 }, allow_nil: true
  validates :note, length: { maximum: 10_000 }, allow_nil: true
  # このサーバのアカウントの補足情報は、数に上限がある(Mastodonの validates :fields, length と同じ)
  validate :profile_fields_within_limit, if: -> { local? && will_save_change_to_fields? }
  # このサーバのアカウントのアバター・ヘッダーの説明は、変えたときだけ長さを確かめる(Mastodonの Account::Avatar・
  # Account::Header と同じ)。他サーバのアカウントの説明は、受け取るときに切って保存する(RemoteActorRecorder)
  validates :avatar_description, length: { maximum: MAX_IMAGE_DESCRIPTION_LENGTH },
                                 if: -> { local? && will_save_change_to_avatar_description? }
  validates :header_description, length: { maximum: MAX_IMAGE_DESCRIPTION_LENGTH },
                                 if: -> { local? && will_save_change_to_header_description? }

  # このサーバのアカウントは1つだけ(ホームのタイムライン・署名付きの取得などは、このサーバのアカウントを
  # 1つとみなして動く)。作るときだけ確かめるので、すでに複数あっても保存はできる。
  # テストでは、このサーバのアカウントをいくつも作るので確かめない
  validate :local_actor_limit, on: :create, if: -> { local? && !Rails.env.test? }

  # スコープ
  scope :local, -> { where(local: true) }
  scope :remote, -> { where(local: false) }
  scope :discoverable, -> { where(discoverable: true) }
  # ドメイン(小文字)のどれかに属する他サーバのアカウント。ハンドルのドメインか、id のホストが当たるもの
  scope :on_domains, ->(domains) { where(domain: domains).or(where(server_host: domains)) }
  # そのドメインのブロックが当たる他サーバのアカウント(server_domains と同じ当て方で、大文字小文字を問わない)。
  # ハンドルを失ったアカウントのドメインは、どのサーバのものでもないので、誰にも当たらない
  scope :covered_by_domain_block, lambda { |domain|
    name = domain.to_s.downcase
    next none if name.blank? || name == INVALID_HANDLE_DOMAIN

    where('LOWER(actors.domain) = :domain OR actors.server_host = :domain', domain: name)
  }

  # ハンドルを失った他サーバのアカウントのドメイン。そのアカウントは「<こちらでのid>@handle.invalid」になる
  # (Mastodonが無効なハンドルをAPIで表す形と同じ)。.invalid は実在しない最上位ドメインなので、
  # 他サーバのアカウントのハンドルとは重ならない
  INVALID_HANDLE_DOMAIN = 'handle.invalid'

  # コールバック
  before_validation :set_ap_urls, if: :local?, on: :create
  before_validation :generate_key_pair, if: :local?, on: :create
  # 共有inboxを列にも保存する(配送先の一括取得はpluckで列を読む。列が空だと、
  # 同じサーバのフォロワーにも1人ずつ配送することになる)
  before_save :store_shared_inbox_url, if: -> { !local? && will_save_change_to_raw_data? }
  # 列はNULLを許さないので、outboxを持たない他サーバのアカウントは空文字で持つ(Mastodonと同じ)
  before_save -> { self.outbox_url ||= '' }, unless: :local?
  # 補足情報のリンクの持ち主を確かめた結果(verified_at)は、値の変わらない欄に引き継ぐ。値の変わった欄では消える。
  # 他サーバのアカウントで、リンク先が指すべきURL(profile_link_back)が変わるときは、どの欄からも消える
  before_save :carry_over_profile_link_marks, if: -> { will_save_change_to_fields? || will_save_change_to_ap_id? || will_save_change_to_raw_data? }
  before_create :set_admin_for_local_users, if: :local?
  after_update :distribute_profile_update, if: :should_distribute_profile_update?
  # パスワードを変えたら、それまでのログインを終わらせる(MastodonのUser#change_password!と同じ)
  after_update -> { web_sessions.delete_all }, if: :saved_change_to_password_digest?

  # すべてのアプリの連携を終わらせる。認可コードとアクセストークンを失効させ、そのトークンの
  # プッシュ通知の購読を消す(MastodonのUser#revoke_access!と同じ)。開いているストリーミングの
  # 接続はStreaming::Hubが切る。失効させたトークンの数を返す
  def revoke_access!
    now = Time.current
    access_grants.where(revoked_at: nil).update_all(revoked_at: now)
    revoked = access_tokens.where(revoked_at: nil).update_all(revoked_at: now)
    WebPushSubscription.where(access_token_id: access_tokens.select(:id)).delete_all
    revoked
  end

  def setting(key)
    preferences[key.to_s]
  end

  def update_setting(key, value)
    current_settings = settings || {}
    update!(settings: current_settings.merge(key.to_s => value))
  end

  def default_settings
    {
      'posting:default:visibility' => 'public',
      'posting:default:sensitive' => false,
      'posting:default:language' => 'ja',
      'posting:default:quote_policy' => QuotePolicy::DEFAULT_SETTING,
      'reading:expand:media' => 'default',
      'reading:expand:spoilers' => false,
      'reading:autoplay:gifs' => true,
      'web:advanced_layout' => false,
      'web:use_blurhash' => true,
      'web:use_pending_items' => false,
      'web:trends' => true,
      'notification_emails' => {
        'follow' => true,
        'reblog' => true,
        'favourite' => true,
        'mention' => true,
        'follow_request' => true,
        'digest' => true
      }
    }
  end

  def preferences
    default_settings.merge(settings || {})
  end

  # ActivityPub URL
  def followers_url
    return super if super.present?

    "#{ap_id}/followers" if local? && ap_id.present?
  end

  def following_url
    return super if super.present?

    "#{ap_id}/following" if local? && ap_id.present?
  end

  def featured_url
    return super if super.present?

    "#{ap_id}/collections/featured" if local? && ap_id.present?
  end

  # 配送先として優先するinbox URL（shared_inboxがあればそちらを使用）
  def preferred_inbox
    shared_inbox_url.presence || inbox_url
  end

  # プロフィールのページのURL(APIのAccountと、アクターの文書の url)。このサーバのアカウントは /@名前 で、id(/users/名前)とは
  # 別(MastodonのActivityPub::TagManager#url_for と同じ)。他サーバのアカウントは、文書の url がアカウントと同じホストの
  # ときだけそれを返す(MastodonのActivityPub::ProcessAccountService#url と同じ。別のホストを指すものは信用しない)
  def public_url
    return remote_profile_url unless local?

    base_url = Rails.application.config.activitypub.base_url
    "#{base_url}/@#{username}"
  end

  # 補足情報のリンクの持ち主の確認で、リンク先のページが rel="me" で指すべきURL。他サーバのアカウントは文書の url、
  # 無いか id と別のホストなら id(Mastodonの ActivityPub::TagManager#url_for と、ProcessAccountService の url || @uri と同じ)
  def profile_link_back
    local? ? public_url : (remote_profile_url.presence || ap_id)
  end

  # 表示メソッド
  def display_name_or_username
    display_name.presence || username
  end

  def full_username
    local? ? username : "#{username}@#{domain}"
  end

  def private_key_object
    ActorKeyManager.new(self).private_key_object
  end

  # ActivityPub JSON-LD representation
  def to_activitypub(request = nil)
    ActorSerializer.new(self).to_activitypub(request)
  end

  # フォロー数・フォロワー数・投稿数を、こちらの記録から数え直す。数え直すのはこのサーバのアカウントだけ。
  # 他サーバのアカウントは、こちらに関係や投稿の一部しか無いので、相手のコレクションの totalItems を
  # 保存し(RemoteActorCountsFetcher)、その後の増減は adjust_remote_count! で足し引きする
  def update_following_count!
    return unless local?

    count = follows.accepted.count
    update_column(:following_count, count)
  end

  def update_followers_count!
    return unless local?

    count = reverse_follows.accepted.count
    update_column(:followers_count, count)
  end

  # このサーバのアカウントの投稿数。DMを除いた投稿と、ブーストを数える(Mastodonの Status#increment_counter_caches
  # と同じ)。投稿・ブーストの作成と削除のたびに、ActivityPubObject と Reblog から数え直す
  def update_posts_count!
    return unless local?

    count = objects.where(object_type: %w[Note Question], local: true).where.not(visibility: 'direct').count + reblogs.count
    update_column(:posts_count, count)
  end

  REMOTE_COUNT_COLUMNS = %i[followers_count following_count posts_count].freeze

  # 他サーバのアカウントの数を delta だけ増減する(0より小さくはしない)。
  # Mastodon の Account#increment_count! / decrement_count! と同じく、読み直さずにSQLで足し引きする
  def adjust_remote_count!(column, delta)
    return if local?
    raise ArgumentError, "unknown count column: #{column}" unless REMOTE_COUNT_COLUMNS.include?(column.to_sym)

    Actor.where(id: id, local: false)
         .update_all(["#{column} = MAX(COALESCE(#{column}, 0) + ?, 0)", delta.to_i])
  end

  # ブロック・ミュートヘルパーメソッド
  def blocking?(actor)
    return false unless actor

    blocks.exists?(target_actor: actor)
  end

  def blocked_by?(actor)
    return false unless actor

    blocked_by.exists?(actor: actor)
  end

  # 期限を過ぎていないミュート
  def active_mutes
    mutes.active
  end

  def muting?(actor)
    return false unless actor

    active_mutes.exists?(target_actor: actor)
  end

  # 会話のミュート(Mastodonの mute_conversation! / unmute_conversation! / muting_conversation? と同じ)。
  # 会話は、その中の投稿で指定する
  def mute_conversation!(status)
    conversation_mutes.find_or_create_by!(conversation_ap_id: status.conversation_key)
  rescue ActiveRecord::RecordNotUnique
    conversation_mutes.find_by!(conversation_ap_id: status.conversation_key)
  end

  def unmute_conversation!(status)
    conversation_mutes.where(conversation_ap_id: status.conversation_key).delete_all
  end

  def muting_conversation?(status)
    return false unless status

    conversation_mutes.exists?(conversation_ap_id: status.conversation_key)
  end

  # ドメインをブロックしているか。アカウントを渡したときは、そのアカウントのハンドルのドメインと
  # id のホストのどちらかをブロックしていれば真(ハンドルのドメインを変えても、サーバのブロックは外れない)
  def domain_blocking?(target)
    domains = target.is_a?(Actor) ? target.server_domains : [target].compact_blank
    return false if domains.empty?

    domain_blocks.exists?(domain: domains)
  end

  # サーバを単位にする扱い(ドメインブロックなど)で、このアカウントに当てはめるドメイン(小文字)。
  # ハンドルのドメインと、それと違うときの id のホスト。このサーバのアカウントには無い
  def server_domains
    return [] if local?

    [domain, server_host].filter_map { |name| name.presence&.downcase }.uniq - [INVALID_HANDLE_DOMAIN]
  end

  # ハンドルを失っているか(同じハンドルが、別の id のアカウントのものになった)
  def invalid_handle?
    !local? && domain == INVALID_HANDLE_DOMAIN
  end

  # ハンドルを手放す(MastodonのAccount#invalidate_username!に当たる)。フォロー・投稿・通知などの記録は
  # このアカウントに残したまま、名前だけを「<id>@handle.invalid」にする。id は記録ごとに違うので、
  # 手放したアカウントどうしでも重ならない。相手のサーバで名前を変えていれば、文書を取り直したときに新しい名前になる
  def invalidate_handle!
    raise ArgumentError, 'A local account keeps its handle' if local?
    return if invalid_handle?

    update_columns(username: id.to_s, domain: INVALID_HANDLE_DOMAIN,
                   server_host: server_host.presence || ActivityPubOrigin.host_of(ap_id) || domain,
                   updated_at: Time.current)
  end

  # Mastodon互換のacctメソッド
  def acct
    local? ? username : "#{username}@#{domain}"
  end

  # Active Storage画像URLの取得
  def avatar_url(skip_accessibility_check: false)
    ActorImageProcessor.new(self).avatar_url(skip_accessibility_check: skip_accessibility_check)
  end

  def header_url
    ActorImageProcessor.new(self).header_url
  end

  def enqueue_avatar_prefetch
    ActorImageProcessor.new(self).enqueue_avatar_prefetch
  end

  def extract_remote_image_url(field_name)
    return nil if raw_data.blank?

    begin
      actor_data = parse_actor_data
      return nil unless actor_data

      extract_image_url(actor_data[field_name])
    rescue JSON::ParserError => e
      log_parse_error(e)
      nil
    rescue StandardError => e
      log_extraction_error(field_name, e)
      nil
    end
  end

  # 配送先inbox一覧(共有inboxがあれば優先し重複を除去)。
  # 共有inboxの列が空のレコードだけ、raw_dataを読んで補う
  def self.delivery_inboxes(relation)
    remote = relation.where(local: false)
    shared = remote.where.not(shared_inbox_url: [nil, '']).pluck(:shared_inbox_url)
    others = remote.where(shared_inbox_url: [nil, ''])
                   .select(:id, :local, :username, :domain, :inbox_url, :shared_inbox_url, :raw_data)
                   .filter_map(&:preferred_inbox)
    (shared + others).uniq
  end

  # 知っている他サーバのドメインの数(/api/v1/instance と管理の API の stats.domain_count)。
  # 索引 idx_actors_local_domain(local, domain)だけで数える。索引に無い列(server_host など)を条件に足すと、
  # 他サーバのアカウントの1行ずつ表を読む形になり、大きな表では数十秒かかる(その間、同じプロセスのほかの要求も止まる)。
  # Mastodon の Instance.count と同じく、ブロックしたドメインも数える。ハンドルを失ったアカウントのドメインは数えない
  def self.known_domain_count
    remote.where.not(domain: INVALID_HANDLE_DOMAIN).distinct.count(:domain)
  end

  # 本文に書かれた @username / @username@domain の表記からアカウントを探す。大文字小文字は区別しない
  # (MastodonのAccount.find_remoteと同じ)。このサーバのドメインが付いた表記は、このサーバのアカウントを指す。
  # 表記どおりのものを先に探し、無ければ大文字小文字を無視して探す。
  # 他サーバのアカウントは、domain の索引で絞ってからユーザ名を比べる(domain は小文字で保存されている)。
  # ハンドルを失ったアカウント(<id>@handle.invalid)は、表記からは探せない(MastodonのAccount.find_remoteと同じ)
  def self.find_handle(username, domain = nil)
    return nil if username.blank?
    return nil if domain.to_s.casecmp?(INVALID_HANDLE_DOMAIN)

    domain = nil if domain.blank? || domain.casecmp?(Rails.application.config.activitypub.domain)
    if domain.nil?
      local.find_by(username: username) || local.where('LOWER(username) = ?', username.downcase).order(:id).first
    else
      remote.find_by(username: username, domain: domain) ||
        remote.where(domain: [domain, domain.downcase].uniq)
              .where('LOWER(username) = ?', username.downcase).order(:id).first
    end
  end

  # API で渡された acct(アカウントの lookup・検索)からアカウントを探す。find_handle と同じだが、
  # ハンドルを失ったアカウントも「<id>@handle.invalid」で探せる(MastodonのResolveAccountServiceと同じ)。
  # 名前が id の表記と完全に同じときだけ当たる(先頭に 0 を付けた数字では引けない)
  def self.find_acct(username, domain = nil)
    return find_handle(username, domain) unless domain.to_s.casecmp?(INVALID_HANDLE_DOMAIN)
    return nil unless username.to_s.match?(/\A[1-9]\d*\z/)

    remote.find_by(id: username.to_i, domain: INVALID_HANDLE_DOMAIN)
  end

  # アカウントが作られた日時。他サーバのアカウントは、アカウントの文書の published(Mastodonはこれを created_at に
  # する)。書かれていない・読めないときは、このサーバが最初に知った日時
  def account_created_at
    return created_at if local?

    data = parse_actor_data
    published = data['published'] if data.is_a?(Hash)
    (Time.zone.parse(published) if published.is_a?(String)) || created_at
  rescue ArgumentError
    created_at
  end

  # Shared inbox URLを取得（ActivityPub federation用）
  def shared_inbox_url
    return self[:shared_inbox_url] if self[:shared_inbox_url].present?
    return nil if raw_data.blank?

    begin
      actor_data = parse_actor_data
      return nil unless actor_data

      actor_data.dig('endpoints', 'sharedInbox')
    rescue JSON::ParserError => e
      Rails.logger.warn "Failed to parse raw_data for shared inbox: #{e.message}"
      nil
    rescue StandardError => e
      Rails.logger.warn "Failed to extract shared inbox URL: #{e.message}"
      nil
    end
  end

  private

  def profile_fields_within_limit
    return if ProfileFields.count(fields) <= ProfileFields::MAX_FIELDS

    errors.add(:fields, :too_long, count: ProfileFields::MAX_FIELDS)
  end

  def remote_profile_url
    remote_profile_url_from(raw_data, ap_id)
  end

  def remote_profile_url_from(data, id)
    return nil unless data.is_a?(String) && data.present?

    url = RemoteObjectConversion.page_url(parse_raw_data_string(data)&.dig('url'))
    url if url && ActivityPubOrigin.same_host?(url, id)
  rescue StandardError
    nil
  end

  def carry_over_profile_link_marks
    if profile_link_back_changing?
      self.fields = ProfileLink.unmark(fields)
    elsif will_save_change_to_fields?
      self.fields = ProfileLink.carry_over(fields_in_database, fields)
    end
  end

  # 他サーバのアカウントの id や文書の url が変わって、リンク先が指すべきURLが変わるか
  def profile_link_back_changing?
    return false if local? || new_record? || !(will_save_change_to_ap_id? || will_save_change_to_raw_data?)

    previous = remote_profile_url_from(raw_data_in_database, ap_id_in_database).presence || ap_id_in_database
    previous != profile_link_back
  end

  def store_shared_inbox_url
    self[:shared_inbox_url] = parse_actor_data&.dig('endpoints', 'sharedInbox').presence
  rescue StandardError
    nil
  end

  def parse_actor_data
    parse_raw_data_string(raw_data) if raw_data.is_a?(String)
  end

  def log_parse_error(error)
    Rails.logger.warn "Failed to parse raw_data for #{username}@#{domain}: #{error.message}"
  end

  def log_extraction_error(field_name, error)
    Rails.logger.warn "Failed to extract #{field_name} URL for #{username}@#{domain}: #{error.message}"
  end

  # raw_dataの文字列をJSONとして読む。JSONでなければnilを返す
  def parse_raw_data_string(data_string)
    JSON.parse(data_string)
  rescue JSON::ParserError
    nil
  end

  # 画像URL抽出ヘルパー
  def extract_image_url(image_data)
    return nil if image_data.blank?

    case image_data
    when String
      image_data
    when Hash
      image_data['url'] || image_data['href']
    when Array
      image_data.first&.dig('url') || image_data.first&.dig('href')
    end
  end

  # RSA鍵ペア生成
  def generate_key_pair
    return unless local? && private_key.blank?

    rsa_key = OpenSSL::PKey::RSA.new(2048)

    self.private_key = rsa_key.to_pem
    self.public_key = rsa_key.public_key.to_pem
  end

  # ActivityPub URL設定
  def set_ap_urls
    return unless local?

    set_primary_ap_urls
    set_collection_ap_urls
  end

  def local_actor_limit
    return unless Actor.local.where.not(id: id).exists?

    errors.add(:local, 'Maximum number of local accounts reached')
  end

  # すべてのローカルユーザを自動的にadminにする
  def set_admin_for_local_users
    self.admin = true if local?
  end

  def set_primary_ap_urls
    base_url = Rails.application.config.activitypub.base_url
    user_base = "#{base_url}/users/#{username}"

    self.ap_id ||= user_base
    self.inbox_url ||= "#{user_base}/inbox"
    self.outbox_url ||= "#{user_base}/outbox"
  end

  def set_collection_ap_urls
    base_url = Rails.application.config.activitypub.base_url
    user_base = "#{base_url}/users/#{username}"

    self[:followers_url] ||= "#{user_base}/followers"
    self[:following_url] ||= "#{user_base}/following"
    self.featured_url ||= "#{user_base}/collections/featured"
  end

  # プロフィール更新を検知
  def should_distribute_profile_update?
    ActorActivityDistributor.new(self).should_distribute_profile_update?
  end

  # プロフィール更新を配信
  def distribute_profile_update
    ActorActivityDistributor.new(self).distribute_profile_update
  end
end
