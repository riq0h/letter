# frozen_string_literal: true

# 配送に失敗した宛先へ、間隔を広げながら送り直すジョブ(1つの宛先につき1つ)。
# Mastodonの配送(ActivityPub::DeliveryWorker)に合わせ、相手が応答しない・5xx・401/408/429のときだけ送り直す。
# 410などそのほかの4xxと501は、相手が受け取らないと答えているので送り直さない(UnavailableServer.delivery_failure?)。
# 回数はMastodonと同じ16回で、間隔はその2倍。失敗が続けば、最初の失敗から4〜6日ほどで諦める
class RedeliverActivityJob < ApplicationJob
  queue_as :default

  MAX_RETRIES = 16

  # 取り消せる操作。送り直すまでに取り消されていたら(投稿の削除、ブーストやお気に入りの取り消し)、
  # 古い操作を後から届けないよう送り直さない
  WITHDRAWABLE_TYPES = %w[Create Announce Like].freeze

  # 配送に失敗した宛先を、retries回目の送り直しとして予定に入れる
  def self.schedule(payload, inbox_url, signing_actor, retries: 1)
    set(wait: retry_delay(retries - 1)).perform_later(payload, inbox_url, signing_actor.id, retries)
  end

  # Mastodonの間隔(count**4 + 15秒に、count**4の半分までのゆらぎを足す)の2倍
  def self.retry_delay(count)
    ((((count**4) + 15) * 2) + rand(0..(count**4))).seconds
  end

  def perform(payload, inbox_url, signing_actor_id, retries)
    signing_actor = Actor.find_by(id: signing_actor_id, local: true)
    return unless signing_actor
    return if withdrawn?(payload)

    domain = UnavailableServer.normalize_domain_name(URI(inbox_url).host)
    if UnavailableServer.unavailable?(domain)
      Rails.logger.info "⏭️ Skipping redelivery to unavailable server: #{domain}"
      return
    end

    result = ActivitySender.new.send_activity(activity: payload, target_inbox: inbox_url, signing_actor: signing_actor)
    record_result(domain, result)

    if result[:success]
      Rails.logger.info "📬 Redelivered #{payload['type']} to #{inbox_url} (retry #{retries})"
    elsif UnavailableServer.delivery_failure?(result)
      retry_later(payload, inbox_url, signing_actor, retries)
    end
  end

  private

  def withdrawn?(payload)
    WITHDRAWABLE_TYPES.include?(payload['type']) && !Activity.exists?(ap_id: payload['id'])
  end

  # 成否の記録に失敗しても(ロックの競合など)、送り直しの予定は続ける(InboxDelivery#recordと同じ)
  def record_result(domain, result)
    if UnavailableServer.delivery_failure?(result)
      UnavailableServer.record_failure(domain, result[:error])
    else
      UnavailableServer.record_success(domain)
    end
  rescue StandardError => e
    Rails.logger.warn "⚠️ Failed to record delivery result for #{domain}: #{e.class}: #{e.message}"
  end

  def retry_later(payload, inbox_url, signing_actor, retries)
    if retries >= MAX_RETRIES
      Rails.logger.warn "📭 Gave up delivering #{payload['type']} #{payload['id']} to #{inbox_url} after #{retries} retries"
    else
      self.class.schedule(payload, inbox_url, signing_actor, retries: retries + 1)
    end
  end
end
