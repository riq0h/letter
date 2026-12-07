# frozen_string_literal: true

# 組み立て済みの活動を、宛先(inbox)へ送る。投稿の配送(SendActivityJob)も、プロフィールの更新・ピン留め
# (ActivityDistribution)も、フォローとその承認・拒否、ブロックとその解除、引用リクエストとその応答も、ここで同じ扱いにする:
# - 配送を止めているサーバ(UnavailableServer)には送らない
# - 成否をサーバごとに記録する(失敗が続いたサーバは配送を止め、成功すれば再開する)。相手が受け取らないと
#   答えた応答(401・408・429を除く4xxと501)と転送(3xx)は、成功とも失敗とも数えない
# - 相手の一時的な不調で届かなければ、RedeliverActivityJob で送り直す
# - まとめて送るときは、応答しないサーバの待ち時間が積み上がらないよう、並べて送る
# (MastodonのActivityPub::DeliveryWorker が宛先ごとに行うことと同じ)
class InboxDelivery
  include DatabaseLockRetryable

  # 同時に送る宛先の数
  CONCURRENCY = 8

  def initialize(payload, signing_actor)
    @payload = payload
    @signing_actor = signing_actor
    # 配送に失敗し続けているサーバ(件数は少ない)。宛先ごとに引かないよう先に読んでおく
    @failing_servers = UnavailableServer.all.index_by(&:domain)
  end

  # 1つの宛先へ送り、ActivitySender の結果を返す。配送を止めているサーバなら送らずに nil。
  # bypass_availability: true なら、配送を止めているサーバにも送る(送り直しも同じ)。Mastodonと同じく、
  # ユーザが自分で始めたフォローの申し込みに使う
  def deliver(inbox_url, bypass_availability: false)
    domain = domain_of(inbox_url)
    if !bypass_availability && @failing_servers[domain]&.unavailable?
      Rails.logger.info "⏭️ Skipping delivery to unavailable server: #{domain}"
      return nil
    end

    result = ActivitySender.new.send_activity(activity: @payload, target_inbox: inbox_url, signing_actor: @signing_actor)
    record(domain, result)
    schedule_redelivery(inbox_url, bypass_availability) if UnavailableServer.delivery_failure?(result)
    result
  end

  # 宛先をまとめて送る。1つの宛先で例外が起きても、ほかの宛先には送る
  def deliver_all(inboxes)
    inboxes = Array(inboxes).uniq
    queue = Queue.new
    inboxes.each { |inbox_url| queue << inbox_url }
    queue.close

    workers = Array.new([CONCURRENCY, inboxes.size].min) do
      Thread.new do
        Rails.application.executor.wrap do
          while (inbox_url = queue.pop)
            deliver_safely(inbox_url)
          end
        end
      end
    end
    # 待機中に配送スレッド側のオートロードを妨げない
    ActiveSupport::Dependencies.interlock.permit_concurrent_loads { workers.each(&:join) }
  end

  private

  def deliver_safely(inbox_url)
    deliver(inbox_url)
  rescue StandardError => e
    Rails.logger.error "💥 Error sending #{@payload['type']} activity to #{inbox_url}: #{e.class}: #{e.message}"
  end

  # 届かなかった宛先の送り直しを予定に入れる。ロックの競合などで登録できなかった宛先は、warnに残して諦める
  # (呼び出したジョブをやり直すと、届いた宛先にも送り直すことになるため)
  def schedule_redelivery(inbox_url, bypass_availability)
    with_database_lock_retry do
      RedeliverActivityJob.schedule(@payload, inbox_url, @signing_actor, bypass_availability: bypass_availability)
    end
  rescue StandardError => e
    Rails.logger.warn "⚠️ Could not schedule redelivery of #{@payload['type']} #{@payload['id']} to #{inbox_url}: " \
                      "#{e.class}: #{e.message}"
  end

  def domain_of(inbox_url)
    UnavailableServer.normalize_domain_name(URI(inbox_url.to_s).host)
  rescue URI::InvalidURIError
    nil
  end

  # 失敗は記録し、成功(2xx)は失敗の記録があったサーバだけ消す(成功のたびに問い合わせない)。
  # どちらでもない応答では記録を変えない(MastodonのActivityPub::DeliveryWorker の unsalvageable と同じ)
  def record(domain, result)
    return if domain.blank?

    if UnavailableServer.delivery_failure?(result)
      UnavailableServer.record_failure(domain, result[:error])
    elsif result[:success] && @failing_servers.key?(domain)
      UnavailableServer.record_success(domain)
    end
  rescue StandardError => e
    Rails.logger.warn "⚠️ Failed to record delivery result for #{domain}: #{e.message}"
  end
end
