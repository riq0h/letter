# frozen_string_literal: true

require_relative '../../../lib/activity_pub'

module ActivityPubVerification
  extend ActiveSupport::Concern
  include SubscribedRelays

  MAX_PAYLOAD_SIZE = 1.megabyte

  # ActivityStreams互換とみなせる@contextの目印。
  # litepubはPleroma/Akkoma系の独自コンテキストで、内部でActivityStreamsを取り込む
  # AS互換コンテキスト（例: https://<domain>/contexts/litepub-0.1.jsonld）
  AS_COMPATIBLE_CONTEXT_MARKERS = [
    'https://www.w3.org/ns/activitystreams',
    'litepub'
  ].freeze

  private

  # Content-Type検証
  def verify_content_type
    content_type = request.content_type

    return if valid_content_type?(content_type)

    Rails.logger.warn "❌ Invalid Content-Type: #{content_type}"
    head :unsupported_media_type
    false
  end

  def valid_content_type?(content_type)
    return false unless content_type

    content_type.include?('application/json') ||
      content_type.include?('application/activity+json') ||
      content_type.include?('application/ld+json')
  end

  # 宛先アクター検索
  def find_target_actor
    username = params[:username]
    @target_actor = Actor.find_by(username: username, local: true)

    return if @target_actor

    Rails.logger.warn "❌ Target actor not found: #{username}"
    head :not_found
    false
  end

  # Activity JSON解析
  def parse_activity_json
    @raw_body = request.body.read(MAX_PAYLOAD_SIZE + 1)

    raise ActivityPub::ValidationError, 'Payload too large' if @raw_body && @raw_body.bytesize > MAX_PAYLOAD_SIZE

    @activity = JSON.parse(@raw_body, max_nesting: 50)

    validate_activity_structure
    check_json_ld_context
  rescue JSON::ParserError => e
    raise ActivityPub::ValidationError, "Invalid JSON: #{e.message}"
  end

  # actor はURIでも、idを持つオブジェクトでもよい(以降は ActivityPubOrigin.value_or_id で読む)
  def validate_activity_structure
    return if @activity.is_a?(Hash) && @activity['type'] && ActivityPubOrigin.value_or_id(@activity['actor']).present?

    raise ActivityPub::ValidationError, 'Invalid activity structure'
  end

  def check_json_ld_context
    context = @activity['@context']

    raise ActivityPub::ValidationError, 'Missing @context in activity' unless context

    return if as_compatible_context?(context)

    Rails.logger.warn "⚠️ Activity @context does not include ActivityStreams namespace: #{context.inspect}"
  end

  def as_compatible_context?(context)
    entries = context.is_a?(Array) ? context : [context]
    entries.any? do |c|
      c.is_a?(String) && AS_COMPATIBLE_CONTEXT_MARKERS.any? { |marker| c.include?(marker) }
    end
  end

  # 未知のアクターが自分自身を対象に送るDelete/Updateは、署名を検証せず受理して捨てる(Mastodonと同じ)。
  # 削除済みアカウントの「アカウント削除」通知は鍵を取得できず(410など)検証に失敗するが、
  # 401を返すと送信元は一時的な失敗とみなして何度も再送し、そのたびに鍵の取得が走る。
  # 知らないアカウントには削除・更新する対象がないので、取りこぼしは生じない
  def skip_unknown_actor_activity
    return unless unknown_affected_actor?

    Rails.logger.info "⏭️ Skipped #{@activity['type']} from unknown actor: #{ActivityPubOrigin.value_or_id(@activity['actor'])}"
    head :accepted
  end

  def unknown_affected_actor?
    return false unless %w[Delete Update].include?(@activity['type'])

    actor_uri = ActivityPubOrigin.value_or_id(@activity['actor'])
    return false if actor_uri.blank?
    return false unless actor_uri == ActivityPubOrigin.value_or_id(@activity['object'])

    !Actor.exists?(ap_id: actor_uri)
  end

  # HTTP Signature検証
  def verify_http_signature
    signature_header = request.headers['Signature']

    raise ActivityPub::SignatureError, 'Missing Signature header' unless signature_header

    verify_signature
  end

  def verify_signature
    actor_uri = ActivityPubOrigin.value_or_id(@activity['actor'])
    Rails.logger.debug { "🔍 Verifying signature for actor: #{actor_uri}" }

    # keyIdを抽出して検証対象のアクターURIを決定
    key_id = signature_key_id

    return verify_relay_signature(key_id, actor_uri) if relay_activity?

    key_actor_uri = key_id&.sub(/#.*$/, '')
    if key_actor_uri.present? && key_actor_uri != actor_uri && !actor_own_key?(key_id, actor_uri)
      # keyIdとactorが不一致 → 転送アクティビティの可能性
      verify_forwarded_activity(key_actor_uri, actor_uri)
      return
    end

    # 通常の署名検証
    perform_signature_verification(actor_uri)
  end

  # keyIdが、actor自身の鍵を指しているか。GoToSocialなどは keyId を「アクターのURI/main-key」の
  # ようなパスにするので、#以降を除いてもアクターのURIにならない。Mastodonと同じく、アクター文書の
  # publicKey.id と照らして確かめる。保存してある文書と合わなければ、取り直して確かめる。
  # 相手のサーバの一時的な不調で取り直せなければ、本人の鍵かどうかを決められないので、
  # ActivityPubHttpClient::TemporaryFailure を上げる(503で返し、送り直してもらう)
  def actor_own_key?(key_id, actor_uri)
    return false unless actor_uri.is_a?(String) && ActivityPubOrigin.same_host?(key_id, actor_uri)

    stored = stored_actor_document(actor_uri)
    return true if public_key_ids(stored).include?(key_id)

    public_key_ids(ActivityPubHttpClient.fetch_verified!(actor_uri)).include?(key_id)
  end

  def stored_actor_document(actor_uri)
    raw = Actor.where(ap_id: actor_uri).pick(:raw_data)
    raw.present? ? JSON.parse(raw) : nil
  rescue JSON::ParserError
    nil
  end

  def public_key_ids(document)
    return [] unless document.is_a?(Hash)

    Array.wrap(document['publicKey']).filter_map { |key| ActivityPubOrigin.value_or_id(key) }
  end

  # リレー経由: リレーサーバの鍵で署名検証を行う（スキップしない）。リレーが他人の活動を
  # 中継してきたものは、転送と同じく本人の操作と確かめられないので、転送として扱う
  def verify_relay_signature(key_id, actor_uri)
    relay_actor_uri = key_id&.sub(/#.*$/, '') || actor_uri # keyIdからfragmentを除去してactor URIを取得
    Rails.logger.debug { "🔀 Relay activity detected, verifying relay signature from: #{relay_actor_uri}" }
    perform_signature_verification(relay_actor_uri)
    @forwarded_by = relay_actor_uri if relay_actor_uri != ActivityPubOrigin.value_or_id(actor_uri)
  end

  # 転送者の署名だけを検証する。actor本人の名義での処理はしない(ForwardedActivityHandling参照)
  def verify_forwarded_activity(forwarder_uri, original_actor_uri)
    Rails.logger.info "🔀 Forwarded activity: signed by #{forwarder_uri}, actor is #{original_actor_uri}"

    verifier = create_signature_verifier
    result = verifier.verify!(forwarder_uri)

    unless result
      Rails.logger.warn "🔐 Forwarded activity signature invalid for #{forwarder_uri}"
      raise ::ActivityPub::SignatureError, 'Forwarded activity signature verification failed'
    end

    @forwarded_by = forwarder_uri
    resume_delivery_to(forwarder_uri)
  end

  def perform_signature_verification(verify_actor_uri)
    verifier = create_signature_verifier

    begin
      signature_result = verifier.verify!(verify_actor_uri)
      Rails.logger.debug { "✅ Signature verification result: #{signature_result}" }

      return resume_delivery_to(verify_actor_uri) if signature_result
    rescue ActivityPubHttpClient::TemporaryFailure
      # 鍵を取りに行った相手のサーバの一時的な不調。署名が合わなかったのとは分けて、503で返す
      raise
    rescue StandardError => e
      Rails.logger.warn "🔐 Signature verification error for #{verify_actor_uri}: #{e.message}"
      Rails.logger.debug { "   Error class: #{e.class}" }
      Rails.logger.debug { "   Headers: #{request.headers['Signature']}" }
      Rails.logger.debug { "   Method: #{request.method}" }
      Rails.logger.debug { "   Path: #{request.fullpath}" }

      # 特定のエラーは詳細ログ
      if e.message.include?('key') || e.message.include?('public') || e.message.include?('signature')
        Rails.logger.debug '   Public key issue detected, actor may have rotated keys'
      end
    end

    Rails.logger.warn "🔐 HTTP signature verification failed for actor: #{verify_actor_uri}"
    raise ::ActivityPub::SignatureError, 'Signature verification failed'
  end

  # 署名を確かめられた相手のサーバは動いているので、配送の失敗記録を消して配送を再開する(Mastodonと同じ)
  def resume_delivery_to(actor_uri)
    UnavailableServer.record_success(URI(actor_uri.to_s).host)
  rescue StandardError => e
    Rails.logger.warn "⚠️ Failed to clear delivery failures for #{actor_uri}: #{e.message}"
  end

  def relay_activity?
    actor_uri = ActivityPubOrigin.value_or_id(@activity['actor'])
    return false unless actor_uri

    active_relays = subscribed_relays

    # 1. 直接リレーサーバからの活動（Accept/Reject等）
    return true if active_relays.any? { |relay| relay.actor_uri == actor_uri }

    # 2. リレー経由の投稿（HTTP SignatureのkeyIdでリレーを判定）
    key_id = signature_key_id
    return false unless key_id

    active_relays.any? { |relay| strict_relay_keyid_check(key_id, relay) }
  end

  # 署名に使われた鍵のID。検証(HttpSignatureVerifier)と同じ読み方で読む(SignatureHeaderParser)。
  # 旧draft形式のSignatureヘッダに同じパラメータが重なっていれば、SignatureError が上がる
  def signature_key_id
    SignatureHeaderParser.key_id(signature: request.headers['Signature'], signature_input: request.headers['Signature-Input'])
  end

  # keyIdがリレーの鍵か。ホストが同じで、keyIdがリレーのアクターのURIで始まれば(「アクターのURI#main-key」など)
  # リレーの鍵とみなす。前方一致なので、同じホストの「…/actor2」のような別のアクターの鍵も含まれるが、
  # 署名はkeyIdの持ち主の鍵で確かめ、持ち主が作者と違えば転送として扱う(verify_relay_signature)
  def strict_relay_keyid_check(key_id, relay)
    key_uri = URI.parse(key_id)
    relay_uri = URI.parse(relay.actor_uri)

    key_uri.host == relay_uri.host &&
      key_id.start_with?(relay.actor_uri)
  rescue URI::InvalidURIError
    false
  end

  def create_signature_verifier
    HttpSignatureVerifier.new(
      method: request.method,
      path: request.fullpath,
      headers: request.headers,
      body: @raw_body
    )
  end

  # 送信者アクター取得・作成。転送・リレー経由の活動では、actor(作者)は手元にあれば使うだけで
  # 取りに行かない。作者が要る処理はジョブ(FetchForwardedObjectJob)が取りに行く
  # (Mastodonも、受信の処理の中で解決するのは署名者だけ)
  def find_or_create_sender
    actor_uri = ActivityPubOrigin.value_or_id(@activity['actor'])
    @sender = Actor.find_by(ap_id: actor_uri)

    return if @sender || @forwarded_by.present?

    fetch_remote_actor(actor_uri)
  end

  # 送り主を取得できなかったときは401で返す。相手のサーバの一時的な不調で取得できなかったときは、
  # ActivityPubHttpClient::TemporaryFailure が上がり、503で返す(handle_signer_fetch_failure)
  def fetch_remote_actor(actor_uri)
    fetcher = ActorFetcher.new
    @sender = fetcher.fetch_and_create(actor_uri, temporary_failure: true)

    raise ActivityPub::SignatureError, "Failed to fetch actor: #{actor_uri}" unless @sender
  end
end
