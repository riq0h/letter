# frozen_string_literal: true

class SendActivityJob < ApplicationJob
  queue_as :default

  retry_on Net::OpenTimeout, Net::ReadTimeout, wait: :polynomially_longer, attempts: 3
  discard_on ActiveRecord::RecordNotFound

  # Activity配信ジョブ。配送を止めているサーバの扱い・成否の記録・送り直し・並べて送ることは InboxDelivery
  # @param activity_id [String] 送信するActivityのID
  # @param target_inboxes [Array<String>] 配信先Inbox URLの配列
  def perform(activity_id, target_inboxes)
    @activity = find_activity(activity_id)
    return unless @activity

    # 配送内容は宛先によらず同じなので1回だけ組み立てる
    activity_data = build_activity_data(@activity)
    InboxDelivery.new(activity_data, @activity.actor).deliver_all(target_inboxes)
    record_delivered
  rescue StandardError => e
    # 宛先ごとの配送の失敗と送り直しの登録の失敗はInboxDeliveryが受け止め、済んだ記録は失敗しても
    # 上げないので、ここに来るのは配送の前の処理(活動を読む・組み立てる)の失敗。
    # 例外を上げ直す(ロックの競合なら、ApplicationJobのretry_onでやり直す)
    Rails.logger.error "💥 SendActivityJob error for activity #{activity_id}: #{e.class}: #{e.message}"
    @activity&.update(
      delivery_attempts: (@activity.delivery_attempts || 0) + 1,
      last_delivery_error: "#{e.class}: #{e.message}"
    )
    raise
  end

  private

  # 送る前に消えた活動(取り消したお気に入り・ブーストの元の活動など)は送らない
  def find_activity(activity_id)
    Activity.find(activity_id)
  rescue ActiveRecord::RecordNotFound
    Rails.logger.info "⏭️ Activity #{activity_id} no longer exists; not delivering it"
    nil
  end

  # 配送の済んだ記録。ロックの競合などで書けなくても、ジョブをやり直して同じ宛先に送り直すことはしない
  def record_delivered
    with_database_lock_retry do
      @activity.update!(delivered: true, delivered_at: Time.current, delivery_attempts: @activity.delivery_attempts + 1)
    end
  rescue StandardError => e
    Rails.logger.warn "⚠️ Delivered activity #{@activity.id} but could not record it: #{e.class}: #{e.message}"
  end

  def build_activity_data(activity)
    ActivityBuilders.build(activity)
  end
end
