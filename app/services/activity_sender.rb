# frozen_string_literal: true

class ActivitySender
  include SsrfProtection

  # Mastodon(接続5秒/読み取り10秒)の2倍。遅いサーバへの配送を取りこぼさない余裕を残しつつ、
  # 応答しないサーバで長く待たない
  OPEN_TIMEOUT = 10
  READ_TIMEOUT = 20
  # 配送先の応答の本文は、失敗をログに残すときの先頭にしか使わない
  RESPONSE_BODY_LIMIT = 4.kilobytes

  def initialize
    @timeout = READ_TIMEOUT
  end

  def send_activity(activity:, target_inbox:, signing_actor:)
    return { success: false, error: 'SSRF protection: blocked' } unless validate_url_for_ssrf!(target_inbox)

    body = activity.to_json
    headers = build_headers(target_inbox, body, signing_actor)

    Rails.logger.info "🔍 Sending #{activity['type']} activity to #{target_inbox} from #{signing_actor.ap_id}"
    Rails.logger.debug { "🔍 Activity body: #{body}" }
    Rails.logger.debug { "🔍 Request headers: #{headers.except('Signature')}" }

    response = perform_request(target_inbox, body, headers)

    handle_response(response, activity['type'], target_inbox)
  rescue Net::OpenTimeout, Net::ReadTimeout => e
    Rails.logger.error "⏰ Activity sending timeout: #{e.message}"
    { success: false, error: "Timeout: #{e.message}" }
  rescue Net::ProtocolError => e
    Rails.logger.error "🔌 Activity sending protocol error: #{e.message}"
    { success: false, error: "Protocol error: #{e.message}" }
  rescue StandardError => e
    Rails.logger.error "💥 Activity sending error: #{e.message}"
    { success: false, error: e.message }
  end

  private

  def build_headers(target_inbox, body, signing_actor)
    date = Time.current.httpdate
    digest = generate_digest(body)
    {
      'Content-Type' => 'application/activity+json',
      'User-Agent' => InstanceConfig.user_agent(:activitypub),
      'Date' => date,
      'Host' => OutboundHttp.host_header(target_inbox),
      'Digest' => digest,
      'Signature' => generate_http_signature(
        method: 'POST',
        url: target_inbox,
        date: date,
        digest: digest,
        actor: signing_actor
      )
    }
  end

  # 確かめたアドレスへ接続して送る。署名の (request-target) と同じく、クエリも付けて送る
  def perform_request(target_inbox, body, headers)
    OutboundHttp.request(:post, target_inbox, headers: headers, body: body,
                                              open_timeout: OPEN_TIMEOUT, read_timeout: @timeout,
                                              max_body_size: RESPONSE_BODY_LIMIT, truncate: true)
  end

  def handle_response(response, activity_type, target_inbox = nil)
    if response.success?
      { success: true, code: response.code }
    else
      error_msg = "#{response.code} - #{body_snippet(response)}"
      Rails.logger.error "❌ #{activity_type} sending failed: #{error_msg}"
      Rails.logger.error "🔍 Target inbox: #{target_inbox}"
      Rails.logger.error "🔍 Response headers: #{response.headers}"
      { success: false, error: error_msg, code: response.code }
    end
  end

  # レスポンスボディの先頭をログ用に安全に切り出す。
  # response.bodyはASCII-8BIT（バイナリ）なので、そのままUTF-8文字列に
  # 補間するとEncoding::UndefinedConversionErrorになり、後続処理まで飛ばされてしまう
  def body_snippet(response)
    response.body.to_s.dup.force_encoding(Encoding::UTF_8).scrub('?')[0, 200]
  end

  # HTTP Signature生成
  def generate_http_signature(method:, url:, date:, digest:, actor:)
    uri = URI(url)

    # request-targetの構築（パス + クエリパラメータ。実際に送るリクエストと同じ）
    request_target_path = uri.request_uri

    # 署名対象文字列構築
    signing_string = [
      "(request-target): #{method.downcase} #{request_target_path}",
      "host: #{OutboundHttp.host_header(uri)}",
      "date: #{date}",
      "digest: #{digest}",
      'content-type: application/activity+json'
    ].join("\n")

    Rails.logger.debug { "🔍 HTTP Signature signing string:\n#{signing_string}" }

    # 秘密鍵で署名（ActorKeyManagerを使用）
    private_key = actor.private_key_object
    unless private_key
      Rails.logger.error "❌ No private key found for actor #{actor.ap_id}"
      return nil
    end

    signature = private_key.sign(OpenSSL::Digest.new('SHA256'), signing_string)
    encoded_signature = Base64.strict_encode64(signature)

    # Signature headerフォーマット（スペースを含めない形式）
    signature_params = [
      "keyId=\"#{actor.ap_id}#main-key\"",
      'algorithm="rsa-sha256"',
      'headers="(request-target) host date digest content-type"',
      "signature=\"#{encoded_signature}\""
    ]

    signature_header = signature_params.join(',')
    Rails.logger.debug { "🔍 HTTP Signature header: #{signature_header}" }
    Rails.logger.debug { "🔍 HTTP Signature header length: #{signature_header.length}" }

    signature_header
  end

  # SHA256ダイジェスト生成
  def generate_digest(body)
    digest = Digest::SHA256.digest(body)
    "SHA-256=#{Base64.strict_encode64(digest)}"
  end
end
