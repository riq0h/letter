# frozen_string_literal: true

class ActorFetcher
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

  # temporary_failure: true なら、相手のサーバの一時的な不調で取得できなかったときに
  # ActivityPubHttpClient::TemporaryFailure を上げる(時間を置いて取り直すジョブが使う)
  def fetch_and_create(actor_uri, temporary_failure: false)
    return nil unless validate_url_for_ssrf!(actor_uri)

    # 重複チェック
    existing_actor = Actor.find_by(ap_id: actor_uri)
    return existing_actor if existing_actor

    # アクターデータ取得
    actor_data = fetch_actor_data(actor_uri, temporary_failure: temporary_failure)

    # アクター作成
    create_actor_from_data(actor_uri, actor_data)
  rescue ActivityPubHttpClient::TemporaryFailure
    raise
  rescue ActivityPub::ActorFetchError => e
    # 取得できない・アカウントとして使えない文書だった(相手のサーバの事情)
    Rails.logger.warn "⚠️ Actor fetch failed for #{actor_uri}: #{e.message}"
    nil
  rescue StandardError => e
    Rails.logger.error "❌ Actor fetch failed for #{actor_uri}: #{e.class}: #{e.message}"
    nil
  end

  def fetch_actor_data(actor_uri, temporary_failure: false)
    actor_data = temporary_failure ? ActivityPubHttpClient.fetch_verified!(actor_uri) : ActivityPubHttpClient.fetch_verified(actor_uri)
    raise ActivityPub::ActorFetchError, "Failed to fetch actor: #{actor_uri}" unless actor_data

    validate_actor_data(actor_data, actor_uri)

    actor_data
  end

  # 保存する項目は、ほかの経路と同じ(RemoteActorRecorder)。アバター・ヘッダーは、ここでは取り込まない
  # (表示のときに元のURLを使い、必要になれば取り込む)
  def create_actor_from_data(actor_uri, actor_data)
    RemoteActorRecorder.create!(actor_data, uri: actor_uri)
  rescue RemoteActorRecorder::Error => e
    raise ActivityPub::ActorFetchError, "Actor creation failed: #{e.message}"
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

  # id(ap_id)は変えず、それ以外を取り直した文書の内容にする。名前(username・domain)は、文書が違うハンドルを
  # 名乗り、WebFingerで確かめられたときだけ変わる(RemoteActorRecorder)。
  # 文書が示すアバター・ヘッダーは、ジョブで取り込む(画像が替わっていれば差し替える)
  def update_existing_actor(actor, actor_data)
    RemoteActorRecorder.update!(actor, actor_data)
  end

  def validate_actor_data(actor_data, expected_uri = nil)
    unless self.class.actor_type?(actor_data['type'])
      raise ActivityPub::ActorFetchError,
            "Invalid actor type: #{actor_data['type']}"
    end

    # outboxは求めない(リレーのアカウントなどは持たない。Mastodonも必須にしない)。
    # 鍵は publicKey でも assertionMethod(Multikey)でもよい
    missing_fields = %w[id inbox].select { |field| actor_data[field].blank? }
    missing_fields << 'publicKey' if RemoteActorRecorder.public_key_pem(actor_data).blank?

    raise ActivityPub::ActorFetchError, "Missing required fields: #{missing_fields.join(', ')}" if missing_fields.any?

    # フェッチしたIDがリクエストしたURIと一致することを検証（なりすまし防止）
    return unless expected_uri && actor_data['id'] != expected_uri

    raise ActivityPub::ActorFetchError,
          "Actor ID mismatch: expected #{expected_uri}, got #{actor_data['id']}"
  end
end
