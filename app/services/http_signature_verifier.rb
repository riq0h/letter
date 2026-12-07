# frozen_string_literal: true

class HttpSignatureVerifier
  include SsrfProtection
  include Rfc9421SignatureVerification
  include SignatureTimeWindow

  attr_reader :method, :path, :headers, :body

  def initialize(method:, path:, headers:, body:)
    @method = method.upcase
    @path = path
    @headers = headers
    @body = body
  end

  def verify!(actor_uri)
    # RFC9421形式の署名(Signature-Inputヘッダで判別)。Mastodon 4.7+は旧draft形式で先に送り、
    # 400か401が返ったときだけこの形式で送り直す。
    # 旧draft形式(下記)とは署名ベースもヘッダ構造も別物のため、経路を分ける
    return verify_rfc9421!(actor_uri) if rfc9421_request?

    signature_params = parse_signature_header
    return false unless signature_params
    return false unless signature_strong_enough?(signature_params)
    return false unless validate_date_header(signature_params)
    return false unless verify_digest_header

    signing_string = build_signing_string(signature_params['headers'], signature_params)
    result = signature_matches_actor_key?(actor_uri, signature: signature_params['signature'], signing_string: signing_string)

    Rails.logger.warn "🔐 Signature mismatch (headers: #{signature_params['headers']})" unless result
    result
  rescue ActivityPubHttpClient::TemporaryFailure
    # 鍵を取りに行った相手のサーバの一時的な不調。署名が合うかどうかはまだ分からないので、失敗とは分けて呼び出し側へ伝える
    raise
  rescue ActivityPub::SignatureError => e
    # 鍵を取得できない(相手のアカウントが消えた・鍵が無いなど)のは相手側の事情
    Rails.logger.warn "Signature verification failed: #{e.message}"
    false
  rescue StandardError => e
    Rails.logger.error "Signature verification failed: #{e.class}: #{e.message}"
    false
  end

  def actor_key_needs_refresh?(actor_uri)
    actor = Actor.find_by(ap_id: actor_uri)
    return false unless actor

    # 24時間以上前に作成されたアクターのキーをリフレッシュ対象とする
    actor.created_at < 24.hours.ago
  end

  # 署名が守っている範囲の確認(MastodonのSignedRequest::HttpSignature#verify_signature_strength!と同じ)。
  # 時刻(dateか(created))、宛先((request-target)かdigest)、GETならhost、POSTならdigestが
  # 署名の対象に入っていなければ受け付けない。入っていないものは、署名を保ったまま差し替えられる
  def signature_strong_enough?(signature_params)
    signed = signed_header_names(signature_params)
    reason = if !signed.intersect?(%w[date (created)])
               'the Date header or (created) pseudo-header must be signed'
             elsif !signed.intersect?(%w[(request-target) digest])
               'the Digest header or (request-target) pseudo-header must be signed'
             elsif method == 'GET' && signed.exclude?('host')
               'the Host header must be signed for a GET request'
             elsif method == 'POST' && signed.exclude?('digest')
               'the Digest header must be signed for a POST request'
             end
    return true unless reason

    Rails.logger.warn "🔐 Signature rejected: #{reason} (headers: #{signature_params['headers']})"
    false
  end

  # 署名の有効期間(Mastodonと同じ規則をやや寛容な数値で、SignatureTimeWindow参照)。
  # 作成時刻には署名の対象になっている値を使う。(created)/(expires)が署名されていればそのパラメータを、
  # そうでなければDateヘッダを見る
  def validate_date_header(signature_params = {})
    signed = signed_header_names(signature_params)
    created_at = if signed.include?('(created)') && signature_params['created'].present?
                   Time.at(signature_params['created'].to_i).utc
                 elsif (date_header = find_header_value('date'))
                   Time.httpdate(date_header).utc
                 end
    expires_at = (Time.at(signature_params['expires'].to_i).utc if signed.include?('(expires)') && signature_params['expires'].present?)

    signature_time_window_valid?(created_at, expires_at)
  rescue ArgumentError
    Rails.logger.warn "🔐 Signature rejected: invalid Date header #{find_header_value('date').inspect}"
    false
  end

  # Digestヘッダーとリクエストボディの一致を検証（改ざん防止）
  def verify_digest_header
    digest_header = find_header_value('digest')

    # POSTリクエストでボディがある場合、Digestヘッダーは必須
    if body.present?
      unless digest_header
        Rails.logger.warn 'Missing Digest header for request with body'
        return false
      end

      # 「SHA-256=値」を探す。複数のアルゴリズムが「,」で並んでいてもよく、アルゴリズム名の
      # 大文字小文字は問わない(Mastodonと同じ)
      offered = digest_header.to_s.split(',').to_h { |part| part.strip.split('=', 2).then { |name, value| [name.to_s.downcase, value.to_s] } }
      unless offered.key?('sha-256')
        Rails.logger.warn "Digest header has no SHA-256 value (offered: #{offered.keys.join(', ')})"
        return false
      end

      expected_digest = Base64.strict_encode64(OpenSSL::Digest::SHA256.digest(body))
      unless ActiveSupport::SecurityUtils.secure_compare(offered['sha-256'], expected_digest)
        Rails.logger.warn 'Digest header does not match request body'
        return false
      end
    end

    true
  end

  private

  def signed_header_names(signature_params)
    signature_params['headers'].to_s.downcase.split
  end

  # Signature header解析(読み方は SignatureHeaderParser)
  def parse_signature_header
    signature_header = headers['Signature']
    raise ActivityPub::SignatureError, 'Missing Signature header' unless signature_header

    params = SignatureHeaderParser.parse_draft_signature(signature_header)

    required_params = %w[keyId algorithm headers signature]
    missing = required_params - params.keys

    raise ActivityPub::SignatureError, "Missing signature parameters: #{missing.join(', ')}" if missing.any?

    params
  end

  # アクターの鍵で署名を確かめる。合わなければ、鍵が替わったのかもしれないので、取り直してもう一度だけ確かめる
  def signature_matches_actor_key?(actor_uri, signature:, signing_string:)
    public_key = fetch_actor_public_key(actor_uri)
    return true if verify_signature(signature: signature, signing_string: signing_string, public_key: public_key)
    return false unless actor_key_needs_refresh?(actor_uri)

    public_key = fetch_actor_public_key(actor_uri, refresh: true)
    verify_signature(signature: signature, signing_string: signing_string, public_key: public_key)
  end

  # アクター公開鍵取得
  def fetch_actor_public_key(actor_uri, refresh: false)
    actor = Actor.find_by(ap_id: actor_uri)

    return parse_public_key(actor.public_key) if !refresh && actor&.public_key.present?

    response = fetch_actor_data(actor_uri)
    public_key_data = extract_public_key_pem(response)

    raise ActivityPub::SignatureError, 'No public key found in actor data' unless public_key_data

    if actor
      actor.update!(public_key: public_key_data)
    else
      create_remote_actor(actor_uri, response)
    end

    parse_public_key(public_key_data)
  end

  # 公開鍵の読み方は、アカウントの登録・更新と同じ(RemoteActorRecorder)
  def extract_public_key_pem(actor_data)
    RemoteActorRecorder.public_key_pem(actor_data)
  end

  # アクターの文書を取りに行く。転送は各段のURLを確かめながら追い、文書のidと応答したURLが一致することを
  # 確かめる(ActivityPubHttpClient#fetch_verified)。署名を求めるサーバ(401・403)には署名付きで取り直す。
  # 相手のサーバの一時的な不調(応答が無い・5xx・429など)で取れなかったときは、ActivityPubHttpClient::TemporaryFailure
  # が上がる。アカウントが消えている(404・410)などは SignatureError
  def fetch_actor_data(actor_uri)
    raise ActivityPub::SignatureError, 'SSRF protection: blocked' unless validate_url_for_ssrf!(actor_uri)

    client = ActivityPubHttpClient.new
    data = client.fetch_verified!(actor_uri)
    raise ActivityPub::SignatureError, "Failed to fetch actor: HTTP #{client.last_status || 'no response'}" unless data

    # 鍵の出所の確認: 文書が名乗るidは、要求したアクターと同じホストのものに限る
    unless ActivityPubOrigin.same_host?(data['id'], actor_uri)
      raise ActivityPub::SignatureError, "Actor document id #{data['id'].inspect} is not on the host of #{actor_uri}"
    end

    data
  end

  # 署名者を登録する。保存する項目は、ほかの経路と同じ(RemoteActorRecorder)。
  # アバター・ヘッダーは、ここでは取り込まない(表示のときに元のURLを使い、必要になれば取り込む)
  def create_remote_actor(actor_uri, actor_data)
    RemoteActorRecorder.create!(actor_data, uri: actor_uri)
  rescue RemoteActorRecorder::Error => e
    raise ActivityPub::SignatureError, "Actor creation failed: #{e.message}"
  end

  # 公開鍵解析(RSAに加えFEP-521a由来のEd25519 PEMも読めるよう汎用リーダを使う)
  def parse_public_key(public_key_pem)
    OpenSSL::PKey.read(public_key_pem)
  rescue StandardError => e
    raise ActivityPub::SignatureError, "Invalid public key format: #{e.message}"
  end

  # 署名文字列構築
  def build_signing_string(headers_list, signature_params = {})
    @signature_params = signature_params
    header_names = headers_list.split
    signature_parts = build_signature_parts(header_names)
    signature_parts.join("\n")
  end

  def build_signature_parts(header_names)
    header_names.map do |header_name|
      part = build_signature_part(header_name)
      part
    end
  end

  def build_signature_part(header_name)
    normalized_name = header_name.downcase
    if normalized_name == '(request-target)'
      build_request_target_header
    elsif %w[(created) (expires)].include?(normalized_name)
      # hs2019の疑似ヘッダ: 署名パラメータの値をそのまま使う
      "#{normalized_name}: #{@signature_params.to_h[normalized_name.delete('()')]}"
    elsif standard_headers.key?(normalized_name)
      build_standard_header(normalized_name)
    else
      build_custom_header(header_name)
    end
  end

  def standard_headers
    {
      'host' => find_header_value('host'),
      'date' => find_header_value('date'),
      'digest' => find_header_value('digest'),
      'content-type' => find_header_value('content-type'),
      'content-length' => find_header_value('content-length')
    }
  end

  def find_header_value(header_name)
    # Railsのheadersオブジェクトは文字列キーではなく、別の形式の可能性
    headers[header_name] ||
      headers[header_name.downcase] ||
      headers[header_name.upcase] ||
      headers[header_name.titleize] ||
      headers.find { |k, _v| k.to_s.downcase == header_name.downcase }&.last
  end

  def build_request_target_header
    "(request-target): #{method.downcase} #{path}"
  end

  def build_standard_header(header_name)
    value = standard_headers[header_name]
    # Mastodon標準: ヘッダー値の前後の空白を除去し、内部の連続空白を単一空白に正規化
    normalized_value = value.to_s.strip.gsub(/\s+/, ' ')
    "#{header_name}: #{normalized_value}"
  end

  def build_custom_header(header_name)
    value = find_header_value(header_name)
    # Mastodon標準: ヘッダー値の正規化
    normalized_value = value.to_s.strip.gsub(/\s+/, ' ')
    "#{header_name.downcase}: #{normalized_value}"
  end

  # 署名検証
  def verify_signature(signature:, signing_string:, public_key:)
    # Base64デコード
    decoded_signature = Base64.decode64(signature.gsub(/\s+/, ''))

    # 署名文字列を正規化
    normalized_signing_string = signing_string.encode('UTF-8', invalid: :replace, undef: :replace)

    # Ed25519(FEP-521a鍵)はダイジェスト指定なしで検証する
    return public_key.verify(nil, decoded_signature, normalized_signing_string) unless public_key.is_a?(OpenSSL::PKey::RSA)

    # RSA-SHA256で検証
    result = public_key.verify('SHA256', decoded_signature, normalized_signing_string)

    # 253バイト署名の場合はパディングして再試行
    unless result
      key_size_bytes = public_key.n.num_bytes
      if decoded_signature.length < key_size_bytes
        padding_needed = key_size_bytes - decoded_signature.length
        adjusted_signature = ("\x00" * padding_needed) + decoded_signature
        result = public_key.verify('SHA256', adjusted_signature, normalized_signing_string)
      end
    end

    result
  rescue StandardError
    false
  end
end
