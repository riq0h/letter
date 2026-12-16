# frozen_string_literal: true

class ActivitySender
  include SsrfProtection

  # Mastodon(接続5秒/読み取り10秒)の2倍。遅いサーバへの配送を取りこぼさない余裕を残しつつ、
  # 応答しないサーバで長く待たない
  OPEN_TIMEOUT = 10
  READ_TIMEOUT = 20
  # 配送先の応答の本文は、失敗をログに残すときの先頭にしか使わない
  RESPONSE_BODY_LIMIT = 4.kilobytes

  def send_activity(activity:, target_inbox:, signing_actor:)
    return { success: false, error: 'SSRF protection: blocked' } unless validate_url_for_ssrf!(target_inbox)

    body = activity.to_json
    headers = build_headers(target_inbox, body, signing_actor)

    Rails.logger.info "🔍 Sending #{activity['type']} activity to #{target_inbox} from #{signing_actor.ap_id}"
    Rails.logger.debug { "🔍 Request headers: #{headers.except('Signature')}" }

    response = perform_request(target_inbox, body, headers)

    handle_response(response, activity['type'], target_inbox)
  rescue Net::OpenTimeout, Net::ReadTimeout => e
    Rails.logger.warn "⏰ #{activity['type']} delivery to #{target_inbox} timed out: #{e.message}"
    { success: false, error: "Timeout: #{e.message}" }
  rescue Net::ProtocolError => e
    Rails.logger.warn "🔌 #{activity['type']} delivery to #{target_inbox} failed: protocol error: #{e.message}"
    { success: false, error: "Protocol error: #{e.message}" }
  rescue StandardError => e
    log_delivery_error(activity, target_inbox, e)
    { success: false, error: e.message }
  end

  private

  def build_headers(target_inbox, body, signing_actor)
    date = Time.current.httpdate
    digest = generate_digest(body)
    {
      'Content-Type' => 'application/activity+json',
      'User-Agent' => InstanceConfig.user_agent,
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
                                              open_timeout: OPEN_TIMEOUT, read_timeout: READ_TIMEOUT,
                                              max_body_size: RESPONSE_BODY_LIMIT, truncate: true)
  end

  # 相手のサーバが断った・失敗した応答(4xx・5xx)は、相手側の事情なのでwarnで1行だけ残す
  def handle_response(response, activity_type, target_inbox = nil)
    return { success: true, code: response.code } if response.success?

    error_msg = "#{response.code} - #{body_snippet(response)}"
    Rails.logger.warn "❌ #{activity_type} delivery to #{target_inbox} failed: #{error_msg}"
    Rails.logger.debug { "🔍 Response headers: #{response.headers}" }
    { success: false, error: error_msg, code: response.code }
  end

  # 接続できない・名前を引けないなどの相手側の事情はwarn、こちらの不具合はerrorで残す
  def log_delivery_error(activity, target_inbox, error)
    message = "#{activity['type']} delivery to #{target_inbox} failed: #{error.class}: #{error.message}"
    case error
    when *OutboundHttp::NETWORK_ERRORS then Rails.logger.warn "🔌 #{message}"
    else Rails.logger.error "💥 #{message}"
    end
  end

  # レスポンスボディの先頭をログ用に安全に切り出す。
  # response.bodyはASCII-8BIT（バイナリ）なので、そのままUTF-8文字列に
  # 補間するとEncoding::UndefinedConversionErrorになり、後続処理まで飛ばされてしまう。
  # エラーページのHTMLなどの改行と続く空白は1つの空白にまとめ、ログの1行に収める
  def body_snippet(response)
    response.body.to_s.dup.force_encoding(Encoding::UTF_8).scrub('?').squish[0, 200]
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

    signature_params.join(',')
  end

  # SHA256ダイジェスト生成
  def generate_digest(body)
    digest = Digest::SHA256.digest(body)
    "SHA-256=#{Base64.strict_encode64(digest)}"
  end
end
