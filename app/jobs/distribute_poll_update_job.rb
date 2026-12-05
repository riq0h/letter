# frozen_string_literal: true

# 自分の投票の今の集計を、他サーバへUpdateで配る(Mastodonの ActivityPub::DistributePollUpdateWorker と同じ)。
# 票が入るたびに送らず、最初の票から DEBOUNCE だけ待って、その間の票をまとめて1回で配る
class DistributePollUpdateJob < ApplicationJob
  queue_as :default
  discard_on ActiveRecord::RecordNotFound

  DEBOUNCE = 3.minutes

  # 予約済みのジョブがあれば何もしない。無ければ DEBOUNCE 後に実行するジョブを積む
  def self.perform_debounced(object_id)
    key = pending_key(object_id)
    return if Rails.cache.read(key)

    Rails.cache.write(key, true, expires_in: DEBOUNCE)
    set(wait: DEBOUNCE).perform_later(object_id)
  end

  def self.pending_key(object_id)
    "distribute_poll_update:#{object_id}"
  end

  def perform(object_id)
    # 集計を読む前に予約の印を消す。これより後に入った票は、次のジョブで配る
    Rails.cache.delete(self.class.pending_key(object_id))

    ActivityPubObject.find(object_id).distribute_poll_update!
  end
end
