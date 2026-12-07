# frozen_string_literal: true

# 他サーバの投稿がメンションしている、まだ知らないアカウントを取りに行き、メンションを記録するジョブ
# (MastodonのMentionResolveWorkerと同じ)。RemoteMentionRecorderが、投稿を取り込んだ少し後に実行するよう積む。
# アカウントを取得できなければ、何もしない。アカウントのサーバが一時的に応答しなかったときは、間を広げながら取り直す
class ResolveMentionJob < ApplicationJob
  queue_as :pull

  # 同じサーバのアカウントは、1つずつ取りに行く。応答の遅いサーバへの取得が重なっても、順番を待つジョブは
  # ワーカーを使わない(solid_queue の blocked)。前のジョブが同じアカウントを記録していれば、取りに行かずに終わる
  limits_concurrency to: 1, key: ->(_object_id, href) { ActivityPubOrigin.host_of(href).to_s }, duration: 15.minutes
  retry_on ActivityPubHttpClient::TemporaryFailure, wait: RemoteFetchBackoff::PULL_WAIT,
                                                    attempts: RemoteFetchBackoff::MENTION_RETRIES + 1 do |job, error|
    Rails.logger.warn "💬 Gave up fetching the mentioned account #{job.arguments.second}: #{error.message}"
  end

  def perform(object_id, href)
    object = ActivityPubObject.find_by(id: object_id, local: false)
    return unless object

    actor = Actor.find_by(ap_id: href) || ActorFetcher.new.fetch_and_create(href, temporary_failure: true)
    return unless actor

    RemoteMentionRecorder.new(object).record_actor(actor)
  end
end
