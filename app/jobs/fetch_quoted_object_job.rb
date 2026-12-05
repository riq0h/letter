# frozen_string_literal: true

# 他サーバの投稿が引用している、まだ知らない投稿を取りに行き、引用を記録するジョブ。
# RemoteQuoteRecorderが、投稿を取り込んだときに積む。取得できなければ、何もしない
class FetchQuotedObjectJob < ApplicationJob
  queue_as :default
  # 投稿を保存するトランザクションの中から積まれる。確定してから積み、巻き戻したときは積まない
  self.enqueue_after_transaction_commit = true

  # 同じサーバの投稿は、1つずつ取りに行く。応答の遅いサーバへの取得が重なっても、順番を待つジョブは
  # ワーカーを使わない(solid_queue の blocked)
  limits_concurrency to: 1, key: ->(_object_id, quoted_uri) { ActivityPubOrigin.host_of(quoted_uri).to_s },
                     duration: 15.minutes

  def perform(object_id, quoted_uri)
    object = ActivityPubObject.find_by(id: object_id, local: false)
    return unless object

    quoted_object = ActivityPubObject.find_by(ap_id: quoted_uri) ||
                    Search::RemoteResolverService.new.resolve_remote_status(quoted_uri, fetch_quote: false)
    return unless quoted_object

    RemoteQuoteRecorder.new(object).record_quote(quoted_object)
  end
end
