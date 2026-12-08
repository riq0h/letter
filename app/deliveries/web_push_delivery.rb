# frozen_string_literal: true

# Webプッシュ通知の配信処理を専門的に扱うDelivery
# 通知タイプ別のペイロード構築と配信ロジックを分離
class WebPushDelivery
  include SsrfProtection

  # 通知の本文の長さ(Mastodonと同じ)
  BODY_LENGTH = 140
  # プッシュサービスへの接続・応答を待つ時間(Mastodonの接続5秒/読み取り10秒の2倍)
  PUSH_OPEN_TIMEOUT = 10
  PUSH_READ_TIMEOUT = 20
  PUSH_RESPONSE_BODY_LIMIT = 4.kilobytes
  # プッシュサービスに届かなかった、または応答を受け取れなかったとみなす失敗
  NETWORK_ERRORS = [Timeout::Error, SocketError, SystemCallError, IOError, OpenSSL::SSL::SSLError,
                    Net::ProtocolError, Net::HTTPBadResponse].freeze
  # Retry-After を付けて返されうる応答(RFC 9110)
  RETRY_AFTER_CODES = [429, 503].freeze

  # 時間を置けば送れる見込みのある失敗(5xx・408・429・接続の失敗)。
  # 送り直すかどうかは呼び出し側(SendWebPushNotificationJob)が決める
  class TemporaryFailure < StandardError
    # プッシュサービスが Retry-After で指定した待ち時間(秒)。指定が無ければ nil
    attr_reader :retry_after

    def initialize(message, retry_after: nil)
      super(message)
      @retry_after = retry_after
    end
  end

  def self.deliver_to_actor(actor, notification_type, title, body, options = {})
    return unless actor&.web_push_subscriptions&.any?

    from_actor = options[:from_actor]
    job_options = options.except(:from_actor)
    # アイコンはジョブが送る直前に決める(相手のサーバへの確認を伴うことがあるので、ここでは待たない)
    job_options = job_options.merge(icon_actor_id: from_actor.id) if from_actor && !job_options.key?(:icon)

    actor.web_push_subscriptions.active.includes(:access_token).find_each do |subscription|
      # 期限切れチェック
      if subscription.expired?
        Rails.logger.info "🧹 Removing expired WebPush subscription for #{actor.username}"
        subscription.destroy
        next
      end

      unless subscription.token_usable?
        Rails.logger.info "🧹 Removing WebPush subscription #{subscription.id} whose access token is no longer valid"
        subscription.destroy
        next
      end

      next unless subscription.should_send_alert?(notification_type)

      # 通知を受け取る相手の制限(全員/フォロー中/フォロワー/なし)
      next if from_actor && !subscription.should_receive_notification_from?(from_actor, actor, notification_type)

      SendWebPushNotificationJob.perform_later(subscription.id, notification_type, title, body, job_options)
    end
  end

  # プッシュサービスの応答まで進めば true(4xxで購読を消したときを含む)、鍵が無効・暗号化の失敗などで
  # 送れなければ false を返す。一時的な失敗は TemporaryFailure を上げる
  def self.deliver_to_subscription(subscription, notification_type, title, body, options = {})
    return false unless vapid_keys_configured?

    payload = subscription.push_payload(notification_type, title, body, options)
    send_push_notification(subscription, payload)
  end

  # 通知タイプ別の配信メソッド
  def self.deliver_follow_notification(follower, target, notification_id = nil)
    return unless target.local?

    deliver_to_actor(
      target,
      'follow',
      "#{follower.display_name_or_username}さんがあなたをフォローしました",
      follower.note.present? ? strip_tags(follower.note) : '',
      build_notification_options(notification_id, "@#{follower.username}", follower)
    )
  end

  def self.deliver_mention_notification(status, mentioned_actor, notification_id = nil)
    return unless mentioned_actor.local?

    deliver_to_actor(
      mentioned_actor,
      'mention',
      "#{status.actor.display_name_or_username}さんからメンション",
      status_text(status),
      build_notification_options(notification_id, status.ap_id, status.actor)
    )
  end

  def self.deliver_favourite_notification(favourite, notification_id = nil)
    return unless favourite.object.actor.local?

    deliver_to_actor(
      favourite.object.actor,
      'favourite',
      "#{favourite.actor.display_name_or_username}さんがいいねしました",
      status_text(favourite.object),
      build_notification_options(notification_id, favourite.object.ap_id, favourite.actor)
    )
  end

  def self.deliver_reblog_notification(reblog, notification_id = nil)
    return unless reblog.object.actor.local?

    deliver_to_actor(
      reblog.object.actor,
      'reblog',
      "#{reblog.actor.display_name_or_username}さんがリブログしました",
      status_text(reblog.object),
      build_notification_options(notification_id, reblog.object.ap_id, reblog.actor)
    )
  end

  def self.deliver_follow_request_notification(follower, target, notification_id = nil)
    return unless target.local?

    deliver_to_actor(
      target,
      'follow_request',
      "#{follower.display_name_or_username}さんからフォローリクエスト",
      follower.note.present? ? strip_tags(follower.note) : '',
      build_notification_options(notification_id, "@#{follower.username}", follower)
    )
  end

  def self.deliver_poll_notification(status, account, notification_id = nil)
    return unless account.local?

    deliver_to_actor(
      account,
      'poll',
      '投票が終了しました',
      status_text(status),
      build_notification_options(notification_id, status.ap_id, status.actor)
    )
  end

  def self.deliver_status_notification(status, account, notification_id = nil)
    return unless account.local?

    deliver_to_actor(
      account,
      'status',
      "#{status.actor.display_name_or_username}さんが投稿しました",
      status_text(status),
      build_notification_options(notification_id, status.ap_id, status.actor)
    )
  end

  def self.deliver_update_notification(status, account, notification_id = nil)
    return unless account.local?

    deliver_to_actor(
      account,
      'update',
      "#{status.actor.display_name_or_username}さんが投稿を編集しました",
      status_text(status),
      build_notification_options(notification_id, status.ap_id, status.actor)
    )
  end

  # 引用した投稿が編集された。status は引用した側(受け取る人)の投稿、editor は引用された投稿を編集した人
  def self.deliver_quoted_update_notification(status, editor, account, notification_id = nil)
    return unless account.local?

    deliver_to_actor(
      account,
      'quoted_update',
      "#{editor.display_name_or_username}さんが、あなたが引用した投稿を編集しました",
      status_text(status),
      build_notification_options(notification_id, status.ap_id, editor)
    )
  end

  def self.deliver_quote_notification(quote_post, notification_id = nil)
    return unless quote_post.quoted_object.actor.local?

    deliver_to_actor(
      quote_post.quoted_object.actor,
      'quote',
      "#{quote_post.actor.display_name_or_username}さんがあなたの投稿を引用しました",
      status_text(quote_post.object),
      build_notification_options(notification_id, quote_post.object.ap_id, quote_post.actor)
    )
  end

  # 通知のアイコン。通知は後から描き直されないので、取り込んでいないアバターは元のURLに届くかを
  # 確かめてから決める(新しい結果があれば問い合わせない)。届かなければ既定の画像になる。
  # 相手のサーバを待つことがあるので、通知を作る処理からではなく、送るジョブから呼ぶ
  def self.notification_icon(from_actor)
    begin
      ActorImageProcessor.new(from_actor).check_remote_avatar
    rescue StandardError => e
      Rails.logger.debug { "Avatar check skipped for push icon of actor #{from_actor.id}: #{e.message}" }
    end
    from_actor.avatar_url
  end

  class << self
    private

    # 通知オプションの構築。from_actorは通知を起こした相手で、アイコンと受け取る相手の制限に使う
    # (アイコンは SendWebPushNotificationJob が、実際に送るときに求める)
    def build_notification_options(notification_id, url_path, from_actor)
      {
        notification_id: notification_id,
        url: build_notification_url(url_path),
        from_actor: from_actor
      }
    end

    # 通知URLの構築
    def build_notification_url(path)
      if path.start_with?('@')
        "#{Rails.application.config.activitypub.base_url}/#{path}"
      else
        path
      end
    end

    # VAPID設定の確認
    def vapid_keys_configured?
      unless vapid_public_key.present? && vapid_private_key.present?
        Rails.logger.warn '⚠️ VAPID keys not configured, skipping push notification'
        return false
      end
      true
    end

    # プッシュ通知の送信
    def send_push_notification(subscription, payload)
      Rails.logger.info "🔐 Validating WebPush keys for #{subscription.actor.username}"

      unless valid_webpush_keys?(subscription)
        handle_invalid_keys(subscription)
        return false
      end

      log_validation_success(subscription)
      perform_webpush_send(subscription, payload)
      true
    rescue ArgumentError, OpenSSL::PKey::ECError => e
      Rails.logger.error "🔐 Encryption error for #{subscription.actor.username}: #{e.message}"
      false
    rescue TemporaryFailure
      raise
    rescue *NETWORK_ERRORS => e
      Rails.logger.warn "📱 WebPush connection failed for #{subscription.actor.username}: #{e.class}: #{e.message}"
      raise TemporaryFailure, "#{e.class}: #{e.message}"
    rescue StandardError => e
      handle_push_error(subscription, e)
    end

    # 無効なキーの処理
    def handle_invalid_keys(subscription)
      Rails.logger.warn "🔐 Invalid WebPush keys for #{subscription.actor.username}, skipping notification"
      Rails.logger.info "🧹 Removing invalid WebPush subscription for #{subscription.actor.username}"
      Announcement.web_push_removed(subscription, :invalid_keys) if subscription.destroy
    end

    # 検証成功ログの出力
    def log_validation_success(subscription)
      Rails.logger.info "✅ WebPush keys validated for #{subscription.actor.username}, sending notification"
    end

    # WebPush送信の実行
    def perform_webpush_send(subscription, payload)
      Rails.logger.info "📱 Sending WebPush notification to #{subscription.endpoint[0..50]}... for #{subscription.actor.username}"

      unless validate_push_endpoint!(subscription.endpoint)
        Rails.logger.warn "🛡️ SSRF: blocked push to #{subscription.endpoint[0..50]}... for #{subscription.actor.username}"
        subscription.destroy
        return
      end

      encrypted = AesgcmEncryption.encrypt(payload.to_json, subscription.p256dh_key, subscription.auth_key)

      response = send_push_request(subscription, encrypted)
      handle_push_response(subscription, response)
    end

    # 確かめたアドレスへ接続して送る。応答の本文は、失敗をログに残すときにしか使わない
    def send_push_request(subscription, encrypted)
      salt_base64 = Base64.urlsafe_encode64(encrypted[:salt]).tr('=', '')
      server_pub_base64 = Base64.urlsafe_encode64(encrypted[:server_public_key]).tr('=', '')
      vapid_headers = build_vapid_headers(subscription.endpoint)

      headers = {
        'Content-Type' => 'application/octet-stream',
        'Content-Encoding' => 'aesgcm',
        'TTL' => WebPushSubscription::PUSH_TTL.to_i.to_s,
        'Urgency' => 'normal',
        'Encryption' => "salt=#{salt_base64}",
        'Authorization' => vapid_headers[:authorization],
        'Crypto-Key' => "dh=#{server_pub_base64};#{vapid_headers[:crypto_key]}",
        'Unsubscribe-URL' => subscription.unsubscribe_url
      }

      OutboundHttp.request(:post, subscription.endpoint, headers: headers, body: encrypted[:ciphertext],
                                                         open_timeout: PUSH_OPEN_TIMEOUT, read_timeout: PUSH_READ_TIMEOUT,
                                                         max_body_size: PUSH_RESPONSE_BODY_LIMIT, truncate: true)
    end

    def handle_push_response(subscription, response)
      if (200...300).cover?(response.code.to_i)
        # プッシュサービスが受け付けたというだけで、端末に届いたとは限らない
        Rails.logger.info "✅ WebPush notification accepted by push service (HTTP #{response.code}) for #{subscription.actor.username}"
        return
      end

      if subscription_rejected?(response.code.to_i)
        Rails.logger.warn "📱 Push subscription rejected (HTTP #{response.code}) for #{subscription.actor.username}, removing subscription"
        Announcement.web_push_removed(subscription, :rejected, code: response.code) if subscription.destroy
        return
      end

      Rails.logger.warn "📱 WebPush notification failed temporarily (HTTP #{response.code}): #{response.message} for #{subscription.actor.username}"
      Rails.logger.warn "Response body: #{response.body}" if response.body.present?
      raise TemporaryFailure.new("HTTP #{response.code}: #{response.message}", retry_after: retry_after_seconds(response))
    end

    # Retry-After(秒数または日時)を、今からの秒数にする。読めなければ nil
    def retry_after_seconds(response)
      return nil unless RETRY_AFTER_CODES.include?(response.code.to_i)

      value = response.headers['Retry-After'].to_s.strip
      return nil if value.empty?
      return value.to_i if value.match?(/\A\d+\z/)

      [(Time.httpdate(value) - Time.current).ceil, 0].max
    rescue ArgumentError
      nil
    end

    # 送信先が4xxを返したら、その購読はもう使えないとみなす(Mastodonと同じ)。
    # タイムアウト(408)と送りすぎ(429)は一時的なものなので残し、5xxと同じく送り直しの対象にする
    def subscription_rejected?(code)
      (400..499).cover?(code) && [408, 429].exclude?(code)
    end

    # プッシュエラーの処理
    def handle_push_error(subscription, error)
      Rails.logger.error "❌ Push notification failed for #{subscription.actor.username}: #{error.message}"
      Rails.logger.error error.backtrace.join("\n") if Rails.env.development?
      false
    end

    # Push endpointのSSRF安全性を検証
    def validate_push_endpoint!(endpoint)
      uri = URI.parse(endpoint.to_s)
      # WebPushエンドポイントはHTTPSのみ許可
      unless uri.scheme == 'https'
        Rails.logger.warn '🛡️ SSRF protection: non-HTTPS push endpoint rejected'
        return false
      end

      ssrf_safe_url?(endpoint)
    rescue URI::InvalidURIError
      false
    end

    # 投稿を元にする通知の本文。注意書き(CW)があれば、隠した本文ではなく注意書きを出す(Mastodonと同じ)
    def status_text(status)
      strip_tags(status.summary.presence || status.content)
    end

    # 通知の本文にする文字列。タグを除いて実体参照を文字に戻してから、Mastodonと同じ長さで切る
    # (切ってから戻すと「&am…」のように実体参照の途中で切れる)
    def strip_tags(html)
      return '' if html.blank?

      Nokogiri::HTML5.fragment(html).text.strip.truncate(BODY_LENGTH)
    end

    def vapid_public_key
      VapidKey.public_pem
    end

    def vapid_private_key
      VapidKey.private_pem
    end

    # WebPush暗号化キーの適切な検証
    def valid_webpush_keys?(subscription)
      return false if subscription.p256dh_key.blank? || subscription.auth_key.blank?
      return false unless vapid_keys_configured?

      perform_webpush_validation(subscription)
    end

    # WebPush検証の実行
    def perform_webpush_validation(subscription)
      AesgcmEncryption.encrypt('validation_test', subscription.p256dh_key, subscription.auth_key)
      true
    rescue ArgumentError, OpenSSL::PKey::ECError, OpenSSL::PKey::EC::Point::Error => e
      Rails.logger.warn "🔐 WebPush key validation failed: #{e.message}"
      false
    rescue StandardError => e
      Rails.logger.warn "🔐 WebPush validation error: #{e.message}"
      false
    end

    # VAPID認証ヘッダーの構築
    def build_vapid_headers(endpoint)
      # audは送信先のオリジン。既定でないポートは付ける(RFC 8292。Mastodonと同じ)
      audience = Addressable::URI.parse(endpoint).normalized_site

      # OpenSSLでECキーを直接処理
      private_key = OpenSSL::PKey::EC.new(vapid_private_key)
      public_key_uncompressed = private_key.public_key.to_bn.to_s(2)
      public_key_base64 = Base64.urlsafe_encode64(public_key_uncompressed).tr('=', '')

      token = JWT.encode(
        {
          aud: audience,
          exp: 24.hours.from_now.to_i,
          sub: vapid_subject
        },
        private_key,
        'ES256',
        typ: 'JWT'
      )

      {
        authorization: "WebPush #{token}",
        crypto_key: "p256ecdsa=#{public_key_base64}"
      }
    end

    # VAPIDのsub(送り手の連絡先)。/configの連絡先メール、無ければ環境変数 CONTACT_EMAIL を mailto: で使う
    # (Mastodonの WebPushRequest は連絡先メールの mailto:)。どちらも無ければ、このサーバのURLにする。
    # RFC 8292 は mailto: か https: のURIを求め、空の「mailto:」はsubを確かめるプッシュサービスに断られる
    def vapid_subject
      email = InstanceConfig.get('instance_contact_email').presence || ENV['CONTACT_EMAIL'].presence
      email ? "mailto:#{email}" : Rails.application.config.activitypub.base_url
    end
  end
end
