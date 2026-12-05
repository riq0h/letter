# frozen_string_literal: true

# Webプッシュ通知の配信処理を専門的に扱うDelivery
# 通知タイプ別のペイロード構築と配信ロジックを分離
class WebPushDelivery
  include SsrfProtection

  # 通知の本文の長さ(Mastodonと同じ)
  BODY_LENGTH = 140

  def self.deliver_to_actor(actor, notification_type, title, body, options = {})
    return unless actor&.web_push_subscriptions&.any?

    from_actor = options[:from_actor]
    job_options = options.except(:from_actor)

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

  class << self
    private

    # 通知オプションの構築。from_actorは通知を起こした相手で、アイコンと受け取る相手の制限に使う
    def build_notification_options(notification_id, url_path, from_actor)
      {
        notification_id: notification_id,
        url: build_notification_url(url_path),
        icon: from_actor.avatar_url,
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
    rescue StandardError => e
      handle_push_error(subscription, e)
    end

    # 無効なキーの処理
    def handle_invalid_keys(subscription)
      Rails.logger.warn "🔐 Invalid WebPush keys for #{subscription.actor.username}, skipping notification"
      Rails.logger.info "🧹 Removing invalid WebPush subscription for #{subscription.actor.username}"
      subscription.destroy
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

    def send_push_request(subscription, encrypted)
      uri = URI.parse(subscription.endpoint)
      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl = uri.scheme == 'https'

      request = Net::HTTP::Post.new(uri.request_uri)
      request['Content-Type'] = 'application/octet-stream'
      request['Content-Encoding'] = 'aesgcm'
      request['TTL'] = WebPushSubscription::PUSH_TTL.to_i.to_s
      request['Urgency'] = 'normal'

      salt_base64 = Base64.urlsafe_encode64(encrypted[:salt]).tr('=', '')
      server_pub_base64 = Base64.urlsafe_encode64(encrypted[:server_public_key]).tr('=', '')

      request['Encryption'] = "salt=#{salt_base64}"

      vapid_headers = build_vapid_headers(subscription.endpoint)
      request['Authorization'] = vapid_headers[:authorization]
      request['Crypto-Key'] = "dh=#{server_pub_base64};#{vapid_headers[:crypto_key]}"
      request['Unsubscribe-URL'] = subscription.unsubscribe_url

      request.body = encrypted[:ciphertext]
      http.request(request)
    end

    def handle_push_response(subscription, response)
      if (200...300).cover?(response.code.to_i)
        Rails.logger.info "✅ WebPush notification sent successfully (HTTP #{response.code}) for #{subscription.actor.username}"
        return
      end

      if subscription_rejected?(response.code.to_i)
        Rails.logger.warn "📱 Push subscription rejected (HTTP #{response.code}) for #{subscription.actor.username}, removing subscription"
        subscription.destroy
        return
      end

      Rails.logger.error "❌ WebPush notification failed (HTTP #{response.code}): #{response.message} for #{subscription.actor.username}"
      Rails.logger.error "Response body: #{response.body}" if response.body.present?
      raise "HTTP #{response.code}: #{response.message}"
    end

    # 送信先が4xxを返したら、その購読はもう使えないとみなす(Mastodonと同じ)。
    # タイムアウト(408)と送りすぎ(429)は一時的なものなので残す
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

    # VAPID公開キー
    def vapid_public_key
      key = ENV['VAPID_PUBLIC_KEY'] || Rails.application.credentials.dig(:vapid, :public_key)
      return nil unless key

      # Base64エンコードされたPEM形式をデコード
      Base64.decode64(key)
    end

    # VAPID秘密キー
    def vapid_private_key
      key = ENV['VAPID_PRIVATE_KEY'] || Rails.application.credentials.dig(:vapid, :private_key)
      return nil unless key

      # Base64エンコードされたPEM形式をデコード
      Base64.decode64(key)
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
      audience = URI.parse(endpoint).then { |uri| "#{uri.scheme}://#{uri.host}" }

      # OpenSSLでECキーを直接処理
      private_key = OpenSSL::PKey::EC.new(vapid_private_key)
      public_key_uncompressed = private_key.public_key.to_bn.to_s(2)
      public_key_base64 = Base64.urlsafe_encode64(public_key_uncompressed).tr('=', '')

      token = JWT.encode(
        {
          aud: audience,
          exp: 24.hours.from_now.to_i,
          sub: "mailto:#{InstanceConfig.get('instance_contact_email') || Rails.application.config.instance_contact_email || 'admin@localhost'}"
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
  end
end
