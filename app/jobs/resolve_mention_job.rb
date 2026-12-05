# frozen_string_literal: true

# 他サーバの投稿がメンションしている、まだ知らないアカウントを取りに行き、メンションを記録するジョブ
# (MastodonのMentionResolveWorkerと同じ)。RemoteMentionRecorderが、投稿を取り込んだ少し後に実行するよう積む。
# アカウントを取得できなければ、何もしない
class ResolveMentionJob < ApplicationJob
  queue_as :default
  # 投稿を保存するトランザクションの中から積まれる。確定してから積み、巻き戻したときは積まない
  self.enqueue_after_transaction_commit = true

  # 同じサーバのアカウントは、1つずつ取りに行く。応答の遅いサーバへの取得が重なっても、順番を待つジョブは
  # ワーカーを使わない(solid_queue の blocked)。前のジョブが同じアカウントを記録していれば、取りに行かずに終わる
  limits_concurrency to: 1, key: ->(_object_id, href) { ActivityPubOrigin.host_of(href).to_s }, duration: 15.minutes

  def perform(object_id, href)
    object = ActivityPubObject.find_by(id: object_id, local: false)
    return unless object

    actor = Actor.find_by(ap_id: href) || ActorFetcher.new.fetch_and_create(href)
    return unless actor

    RemoteMentionRecorder.new(object).record_actor(actor)
  end
end
