# frozen_string_literal: true

# 他サーバのアカウントの投稿数・フォロー数・フォロワー数を、相手のサーバのコレクションから読んで
# 保存するジョブ。アカウントを登録・取り直したときやプロフィールの更新(Update)を受け取ったとき、
# プロフィールを開いたときに積む。相手のサーバへ3回取りに行くので、受信や表示の処理とは別に動かす。
# 取得の失敗は RemoteActorCountsFetcher が受け止めて数を据え置くので、再試行はしない
class FetchRemoteActorCountsJob < ApplicationJob
  queue_as :default
  limits_concurrency to: 1, key: ->(actor_id) { actor_id }, duration: 1.hour

  def perform(actor_id)
    actor = Actor.find_by(id: actor_id, local: false)
    return unless actor

    RemoteActorCountsFetcher.new.sync(actor)
  end
end
