# frozen_string_literal: true

# 自分のプロフィールの更新(Update)を、こちらのアカウントを知っているはずのサーバへ配る
# (MastodonのActivityPub::UpdateDistributionWorkerと同じ。宛先はAccountReachFinder)
class SendProfileUpdateJob < ApplicationJob
  include ActivityDistribution

  # 続けて起きた変更(アバター・ヘッダー・自己紹介を1回の保存で変えたときなど)を、1回のUpdateにまとめて
  # 送るための待ち時間(MastodonのUpdateDistributionWorker::DEBOUNCE_DELAYと同じ)
  DEBOUNCE_DELAY = 5.seconds
  # 積んだジョブが動かなかったときに、次の変更を止め続けないよう、まだ送っていないことの印はこの時間で消す
  PENDING_MARK_TTL = 10.minutes

  queue_as :push

  # まだ送っていないUpdateのジョブがあれば、新しく積まない。そのジョブは動いた時点のプロフィールを送るので、
  # 後から起きた変更も含まれる
  def self.enqueue_debounced(actor_id)
    return unless mark_pending(actor_id)

    begin
      set(wait: DEBOUNCE_DELAY).perform_later(actor_id)
    rescue StandardError
      Rails.cache.delete(pending_key(actor_id))
      raise
    end
  end

  # 印を書けたとき(まだ積まれていないとき)に true。キャッシュが使えないときは、まとめずに積む
  def self.mark_pending(actor_id)
    Rails.cache.write(pending_key(actor_id), true, expires_in: PENDING_MARK_TTL, unless_exist: true)
  rescue StandardError
    true
  end

  def self.pending_key(actor_id)
    "profile_update_pending:#{actor_id}"
  end

  def perform(actor_id)
    # 送る内容を作る前に印を消す。これより後の変更は、新しく積まれるジョブが送る
    Rails.cache.delete(self.class.pending_key(actor_id))

    actor = Actor.find_by(id: actor_id)
    return if actor.nil? || !actor.local?

    update_activity = build_update_activity(actor)
    distribute_activity(update_activity, actor, inboxes: AccountReachFinder.new(actor).inboxes)
  end

  private

  def build_update_activity(actor)
    {
      '@context' => Rails.application.config.activitypub.context_url,
      'id' => "#{actor.ap_id}#updates/#{Time.current.to_i}",
      'type' => 'Update',
      'actor' => actor.ap_id,
      'to' => ['https://www.w3.org/ns/activitystreams#Public'],
      'object' => actor.to_activitypub
    }
  end
end
