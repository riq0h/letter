# frozen_string_literal: true

# 1つの購読へプッシュ通知を送る(MastodonのWeb::PushNotificationWorkerにあたる)。
# プッシュサービスの5xx・408・429や接続の失敗は、間を空けて送り直す
class SendWebPushNotificationJob < ApplicationJob
  queue_as :default

  # 送り直す回数(Mastodonの retry: 5 の2倍)
  MAX_RETRIES = 10
  # プッシュサービスが指定した待ち時間(Retry-After)に従う上限
  MAX_RETRY_AFTER = 1.hour

  # count 回目(0始まり)の送り直しまでの秒数。Sidekiqの既定(Mastodonが使う)の2倍で、
  # 30秒ほどから始まり、10回目は3時間半あまりになる
  def self.backoff(count)
    2 * ((count**4) + 15 + (rand(10) * (count + 1)))
  end

  def perform(subscription_id, notification_type, title, body, options = {})
    subscription = WebPushSubscription.find_by(id: subscription_id)
    return unless subscription

    options = options.symbolize_keys
    # 送り直しのときに通知が消えていれば送らない(MastodonのWeb::PushNotificationWorker#performと同じ)
    return if executions > 1 && notification_gone?(options[:notification_id])

    WebPushDelivery.deliver_to_subscription(subscription, notification_type, title, body, with_icon(options))
  rescue WebPushDelivery::TemporaryFailure => e
    retry_later(subscription_id, e)
  end

  private

  # アイコンを決めて options に入れる。取り込んでいない相手のアバターは、元のURLに届くかの確認
  # (相手のサーバへのHEAD)を伴うことがあるので、通知を作る処理ではなくここで行う。
  # icon が渡されていれば、それをそのまま使う
  def with_icon(options)
    icon_actor_id = options[:icon_actor_id]
    options = options.except(:icon_actor_id)
    return options if options[:icon].present? || icon_actor_id.blank?

    from_actor = Actor.find_by(id: icon_actor_id)
    from_actor ? options.merge(icon: WebPushDelivery.notification_icon(from_actor)) : options
  end

  def notification_gone?(notification_id)
    notification_id.present? && !Notification.exists?(id: notification_id)
  end

  def retry_later(subscription_id, error)
    if executions > MAX_RETRIES
      Rails.logger.error "❌ WebPush notification to subscription #{subscription_id} given up after #{executions} attempts: #{error.message}"
      return
    end

    wait = [self.class.backoff(executions - 1), error.retry_after.to_i.clamp(0, MAX_RETRY_AFTER.to_i)].max
    Rails.logger.warn "📱 WebPush notification to subscription #{subscription_id} will be retried in #{wait}s " \
                      "(attempt #{executions}): #{error.message}"
    retry_job(wait: wait.seconds, error: error)
  end
end
