# frozen_string_literal: true

require_relative 'concerns/actor_attachment_processing'
require_relative 'concerns/featured_collection_fetching'

class HttpSignatureVerifier
  include ActorAttachmentProcessing
  include FeaturedCollectionFetching
  include ActorIdentityResolver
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
    # Mastodon 4.7+はRFC9421形式で先に署名してくる(Signature-Inputヘッダで判別)。
    # 旧draft形式(下記)とは署名ベースもヘッダ構造も別物のため、経路を分ける
    return verify_rfc9421!(actor_uri) if rfc9421_request?

    signature_params = parse_signature_header
    return false unless signature_params
    return false unless signature_strong_enough?(signature_params)
    return false unless validate_date_header(signature_params)
    return false unless verify_digest_header

    # 初回署名検証試行
    public_key = fetch_actor_public_key(actor_uri)
    return false unless public_key

    signing_string = build_signing_string(signature_params['headers'], signature_params)

    result = verify_signature(
      signature: signature_params['signature'],
      signing_string: signing_string,
      public_key: public_key
    )

    # 失敗時のフォールバック: アクターキーリフレッシュ
    if !result && actor_key_needs_refresh?(actor_uri)
      public_key = fetch_actor_public_key(actor_uri, refresh: true)
      result = verify_signature(
        signature: signature_params['signature'],
        signing_string: signing_string,
        public_key: public_key
      )
    end

    Rails.logger.warn "🔐 Signature mismatch (headers: #{signature_params['headers']})" unless result
    result
  rescue ActivityPub::SignatureError => e
    # 鍵を取得できない(相手のアカウントが消えた・サーバが応答しないなど)のは相手側の事情
    Rails.logger.warn "Signature verification failed: #{e.message}"
    false
  rescue StandardError => e
    Rails.logger.error "Signature verification failed: #{e.message}"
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

  # Signature header解析
  def parse_signature_header
    signature_header = headers['Signature']
    raise ActivityPub::SignatureError, 'Missing Signature header' unless signature_header

    params = {}

    # keyId="...",algorithm="...",headers="...",signature="..."
    # hs2019の created / expires は引用符なしの整数(created=1402170695)
    signature_header.scan(/(\w+)=(?:"([^"]*)"|(\d+))/) do |key, quoted, number|
      params[key] = quoted || number
    end

    required_params = %w[keyId algorithm headers signature]
    missing = required_params - params.keys

    raise ActivityPub::SignatureError, "Missing signature parameters: #{missing.join(', ')}" if missing.any?

    params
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
      create_remote_actor(actor_uri, response, public_key_data)
    end

    parse_public_key(public_key_data)
  end

  # actorドキュメントから公開鍵PEMを抽出する。
  # 旧publicKey.publicKeyPemを優先し、無ければFEP-521aのassertionMethod(Multikey)から
  # 復元する(publicKeyPemを廃止した実装への追従。RSA/Ed25519対応)
  def extract_public_key_pem(actor_data)
    pem = actor_data.dig('publicKey', 'publicKeyPem')
    return pem if pem.present?

    methods = actor_data['assertionMethod']
    methods = [methods] if methods.is_a?(Hash)
    return nil unless methods.is_a?(Array)

    methods.each do |m|
      next unless m.is_a?(Hash) && m['type'] == 'Multikey'

      key = MultikeyCodec.decode(m['publicKeyMultibase'])
      return key.public_to_pem if key
    end
    nil
  end

  # アクターデータ取得
  def fetch_actor_data(actor_uri)
    raise ActivityPub::SignatureError, 'SSRF protection: blocked' unless validate_url_for_ssrf!(actor_uri)

    uri = URI(actor_uri)
    http = configure_http_client(uri)
    request = build_actor_request(uri)
    response = http.request(request)

    data = if response.code == '200'
             # 鍵を取り込むアクターの文書は、ActivityPubのContent-Typeで返されたものに限る(Mastodonと同じ)
             unless ActivityPubContentType.acceptable?(response['content-type'])
               raise ActivityPub::SignatureError, "Actor document has an unexpected content type: #{response['content-type'].inspect}"
             end

             JSON.parse(response.body)
           elsif %w[401 403].include?(response.code)
             # Mastodon 5.0以降、アカウント取得に署名を必須にするサーバがある(無署名だと401)。
             # 署名付きで取り直す(idと取得元の一致も検証される)
             fetch_actor_data_signed(actor_uri)
           end
    validate_response(response) unless data

    # 鍵の出所の確認: 文書が名乗るidは、要求したアクターと同じホストのものに限る
    unless ActivityPubOrigin.same_host?(data['id'], actor_uri)
      raise ActivityPub::SignatureError, "Actor document id #{data['id'].inspect} is not on the host of #{actor_uri}"
    end

    data
  rescue JSON::ParserError => e
    raise ActivityPub::SignatureError, "Invalid JSON in actor response: #{e.message}"
  rescue StandardError => e
    raise ActivityPub::SignatureError, "Network error fetching actor: #{e.message}"
  end

  def fetch_actor_data_signed(actor_uri)
    signer = Actor.find_by(local: true)
    return nil unless signer

    ActivityPubHttpClient.fetch_verified(actor_uri, signing_actor: signer)
  end

  # リモートアクター作成
  def create_remote_actor(actor_uri, actor_data, public_key_data)
    uri = URI(actor_uri)
    username = actor_data['preferredUsername'] || File.basename(uri.path)
    domain = uri.host

    attrs = {
      ap_id: actor_uri,
      username: username,
      domain: domain,
      display_name: decode_actor_display_name(actor_data),
      note: decode_actor_note(actor_data),
      actor_type: ActorFetcher.actor_type_of(actor_data['type']) || 'Person',
      inbox_url: actor_data['inbox'],
      outbox_url: actor_data['outbox'],
      followers_url: actor_data['followers'],
      following_url: actor_data['following'],
      featured_url: extract_featured_url(actor_data['featured']),
      public_key: public_key_data,
      raw_data: actor_data.to_json,
      fields: extract_fields_from_attachments(actor_data).to_json,
      local: false
    }

    actor = Actor.create!(attrs)

    # Featured Collection（ピン留め投稿）を取得
    fetch_featured_collection_async(actor)

    actor
  rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique => e
    resolved = resolve_actor_identity_conflict(actor_uri, username, domain, attrs)
    return resolved if resolved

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

  def configure_http_client(uri)
    http = Net::HTTP.new(uri.host, uri.port)
    http.use_ssl = (uri.scheme == 'https')
    http.read_timeout = 10
    http.open_timeout = 5
    http
  end

  def build_actor_request(uri)
    # アクターのidにはクエリ付きのもの(WordPressの ?author=1 など)もあるので、クエリも付けて取りに行く
    request = Net::HTTP::Get.new(uri.request_uri)
    request['Accept'] = ActivityPubHttpClient::ACCEPT_HEADERS
    request['User-Agent'] = InstanceConfig.user_agent(:activitypub)
    request
  end

  def validate_response(response)
    raise ActivityPub::SignatureError, "Failed to fetch actor: HTTP #{response.code}" unless response.code == '200'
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
