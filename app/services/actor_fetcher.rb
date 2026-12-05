# frozen_string_literal: true

require 'net/http'
require_relative 'concerns/actor_attachment_processing'
require_relative 'concerns/featured_collection_fetching'
require_relative 'concerns/emoji_tag_processing'

class ActorFetcher
  include ActorAttachmentProcessing
  include FeaturedCollectionFetching
  include EmojiTagProcessing
  include ActorIdentityResolver
  include SsrfProtection

  # アカウントとして受け入れるアクターの種類(Mastodonの ActivityPub::FetchRemoteActorService と同じ5種類)
  ACTOR_TYPES = %w[Application Group Organization Person Service].freeze

  # typeが配列で来ても、どれかが受け入れる種類ならアカウントとみなす
  def self.actor_type?(type)
    actor_type_of(type).present?
  end

  # 保存するアカウントの種類。typeが配列なら、受け入れる種類のうち最初のもの
  def self.actor_type_of(type)
    Array(type).find { |t| ACTOR_TYPES.include?(t) }
  end

  def initialize
    @timeout = 15
  end

  def fetch_and_create(actor_uri)
    return nil unless validate_url_for_ssrf!(actor_uri)

    # 重複チェック
    existing_actor = Actor.find_by(ap_id: actor_uri)
    return existing_actor if existing_actor

    # アクターデータ取得
    actor_data = fetch_actor_data(actor_uri)

    # アクター作成
    create_actor_from_data(actor_uri, actor_data)
  rescue StandardError => e
    Rails.logger.error "❌ Actor fetch failed: #{e.message}"
    nil
  end

  def fetch_actor_data(actor_uri)
    actor_data = ActivityPubHttpClient.fetch_verified(actor_uri)
    raise ActivityPub::ActorFetchError, "Failed to fetch actor: #{actor_uri}" unless actor_data

    validate_actor_data(actor_data, actor_uri)

    actor_data
  end

  def create_actor_from_data(actor_uri, actor_data)
    uri = URI(actor_uri)
    username, domain = extract_actor_identity(actor_data, uri)
    public_key_pem = extract_public_key(actor_data)

    attrs = build_actor_attributes(actor_uri, actor_data, username, domain, public_key_pem)
    actor = Actor.create!(attrs)

    # emoji情報を処理
    process_emoji_tags(actor_data['tag'], domain: actor.domain)

    # Featured Collection（ピン留め投稿）を取得
    fetch_featured_collection_async(actor)

    actor
  rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique => e
    resolved = resolve_actor_identity_conflict(actor_uri, username, domain, attrs)
    return resolved if resolved

    Rails.logger.error "Actor creation failed: #{e.message}"
    raise ActivityPub::ActorFetchError, "Database error: #{e.message}"
  end

  # 既存のリモートアクターをAPドキュメントから再取得し、プロフィール/raw_data/画像を更新する。
  # fetch_and_createは既存アクターを素通りさせる(重複取得防止)ため、明示的な更新はこちらを使う。
  def refresh(actor)
    return nil unless actor && !actor.local?
    return nil unless validate_url_for_ssrf!(actor.ap_id)

    actor_data = fetch_actor_data(actor.ap_id)
    update_existing_actor(actor, actor_data)
    actor
  rescue StandardError => e
    Rails.logger.warn "⚠️ Actor refresh failed for #{actor&.ap_id}: #{e.message}"
    nil
  end

  private

  def update_existing_actor(actor, actor_data)
    uri = URI(actor.ap_id)
    username, domain = extract_actor_identity(actor_data, uri)
    public_key_pem = extract_public_key(actor_data)
    attrs = build_actor_attributes(actor.ap_id, actor_data, username, domain, public_key_pem)

    # 同一性の根幹(ap_id/username/domain/local)は変更しない。表示系・URL群・raw_dataのみ更新
    actor.update!(attrs.except(:ap_id, :username, :domain, :local))

    process_emoji_tags(actor_data['tag'], domain: actor.domain)
    reattach_remote_images(actor, actor_data)
  end

  # 更新後の最新データでアバター/ヘッダーを再添付(添付済みなら差し替え)。
  # ダウンロードは修正済みのUA/タイムアウト付きfetch_image_response経由。
  def reattach_remote_images(actor, actor_data)
    ActorCreationService.new.send(:attach_remote_images, actor, actor_data)
  end

  def validate_actor_data(actor_data, expected_uri = nil)
    unless self.class.actor_type?(actor_data['type'])
      raise ActivityPub::ActorFetchError,
            "Invalid actor type: #{actor_data['type']}"
    end

    required_fields = %w[id inbox outbox publicKey]
    missing_fields = required_fields.select { |field| actor_data[field].blank? }

    raise ActivityPub::ActorFetchError, "Missing required fields: #{missing_fields.join(', ')}" if missing_fields.any?

    # フェッチしたIDがリクエストしたURIと一致することを検証（なりすまし防止）
    return unless expected_uri && actor_data['id'] != expected_uri

    raise ActivityPub::ActorFetchError,
          "Actor ID mismatch: expected #{expected_uri}, got #{actor_data['id']}"
  end

  def extract_actor_identity(actor_data, uri)
    username = actor_data['preferredUsername'] ||
               actor_data['name']&.downcase&.gsub(/[^a-zA-Z0-9_]/, '') ||
               File.basename(uri.path)
    domain = uri.host
    [username, domain]
  end

  def extract_public_key(actor_data)
    public_key_pem = actor_data.dig('publicKey', 'publicKeyPem')
    raise ActivityPub::ActorFetchError, 'Missing public key in actor data' unless public_key_pem

    public_key_pem
  end

  def build_actor_attributes(actor_uri, actor_data, username, domain, public_key_pem)
    {
      ap_id: actor_uri,
      username: username,
      domain: domain,
      display_name: decode_actor_display_name(actor_data),
      note: decode_actor_note(actor_data),
      actor_type: self.class.actor_type_of(actor_data['type']),
      inbox_url: actor_data['inbox'],
      outbox_url: actor_data['outbox'],
      followers_url: actor_data['followers'],
      following_url: actor_data['following'],
      featured_url: extract_featured_url(actor_data['featured']),
      public_key: public_key_pem,
      raw_data: actor_data.to_json,
      fields: extract_fields_from_attachments(actor_data).to_json,
      local: false,
      discoverable: actor_data['discoverable'] != false,
      bot: actor_data['bot'] == true,
      manually_approves_followers: actor_data['manuallyApprovesFollowers'] == true
    }
  end
end
