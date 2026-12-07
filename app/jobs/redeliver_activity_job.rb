# frozen_string_literal: true

# 配送に失敗した宛先へ、間隔を広げながら送り直すジョブ(1つの宛先につき1つ)。
# Mastodonの配送(ActivityPub::DeliveryWorker)に合わせ、相手が応答しない・5xx・401/408/429のときだけ送り直す。
# 410などそのほかの4xxと501は、相手が受け取らないと答えているので送り直さない(UnavailableServer.delivery_failure?)。
# 回数はMastodonと同じ16回で、間隔はその2倍。失敗が続けば、最初の失敗から4〜6日ほどで諦める。
# そのあいだの失敗は日ごとに数えられ、失敗した日が重なったサーバへは配送を止める(UnavailableServer)
class RedeliverActivityJob < ApplicationJob
  queue_as :default

  MAX_RETRIES = 16

  # 配送に失敗した宛先を、retries回目の送り直しとして予定に入れる。
  # bypass_availability: true なら、配送を止めているサーバにも送り直す(InboxDelivery#deliver)
  def self.schedule(payload, inbox_url, signing_actor, retries: 1, bypass_availability: false)
    options = bypass_availability ? { bypass_availability: true } : {}
    set(wait: retry_delay(retries - 1)).perform_later(payload, inbox_url, signing_actor.id, retries, **options)
  end

  # Mastodonの間隔(count**4 + 15秒に、count**4の半分までのゆらぎを足す)の2倍
  def self.retry_delay(count)
    ((((count**4) + 15) * 2) + rand(0..(count**4))).seconds
  end

  def perform(payload, inbox_url, signing_actor_id, retries, bypass_availability: false)
    signing_actor = Actor.find_by(id: signing_actor_id, local: true)
    return unless signing_actor
    return if withdrawn?(payload)

    @bypass_availability = bypass_availability
    domain = UnavailableServer.normalize_domain_name(URI(inbox_url).host)
    if !bypass_availability && UnavailableServer.unavailable?(domain)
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

  # 送り直すまでに取り消された操作か(投稿の削除、ブースト・お気に入り・フォロー・ブロックの取り消し、
  # フォロワーから外した相手への承認、承認済みか取りやめた引用の承認リクエスト)。
  # 古い操作を取り消しの後から届けないよう、送り直さない。そのほかの活動は調べずに送る
  def withdrawn?(payload)
    id = payload['id']
    case payload['type']
    when 'Create', 'Announce', 'Like' then !Activity.exists?(ap_id: id)
    when 'Follow' then !Follow.exists?(follow_activity_ap_id: id)
    when 'Block' then !Block.exists?(ap_id: id)
    when 'Accept' then follow_accept_withdrawn?(payload['object']) || feature_accept_withdrawn?(payload)
    when 'QuoteRequest' then QuotePost.from_quote_request_ap_id(id).then { |quote_post| quote_post.nil? || quote_post.approved? }
    else false
    end
  end

  def follow_accept_withdrawn?(object)
    object.is_a?(Hash) && object['type'] == 'Follow' && !Follow.exists?(follow_activity_ap_id: object['id'], accepted: true)
  end

  # コレクションに載ることへの承認で、同意をもう取り消してあるか(resultは同意の証明のURL)
  def feature_accept_withdrawn?(payload)
    payload['id'].to_s.include?('#accepts/feature_requests/') && !FeatureAuthorization.exists?(ap_id: payload['result'])
  end

  # 失敗は記録し、成功(2xx)なら失敗の記録を消す。相手が受け取らないと答えた応答では記録を変えない。
  # 成否の記録に失敗しても(ロックの競合など)、送り直しの予定は続ける(InboxDelivery#recordと同じ)
  def record_result(domain, result)
    if UnavailableServer.delivery_failure?(result)
      UnavailableServer.record_failure(domain, result[:error])
    elsif result[:success]
      UnavailableServer.record_success(domain)
    end
  rescue StandardError => e
    Rails.logger.warn "⚠️ Failed to record delivery result for #{domain}: #{e.class}: #{e.message}"
  end

  def retry_later(payload, inbox_url, signing_actor, retries)
    if retries >= MAX_RETRIES
      Rails.logger.warn "📭 Gave up delivering #{payload['type']} #{payload['id']} to #{inbox_url} after #{retries} retries"
    else
      self.class.schedule(payload, inbox_url, signing_actor, retries: retries + 1, bypass_availability: @bypass_availability)
    end
  end
end
