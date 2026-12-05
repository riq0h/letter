# frozen_string_literal: true

# 他サーバのアカウントのアバター・ヘッダーを取り込んで添付するジョブ。プロフィールの更新(Update)を
# 受け取ったときやアカウントを登録・取り直したときに、受信の処理とは別に動かす(Mastodonも受信は
# ワーカーで処理する)。画像のURLは、ジョブが動いた時点のアカウントの文書(raw_data)から読むので、
# 積んだあとに届いた更新で替わった古い画像は取り込まない。
# 共有inboxと個人のinboxに同じ更新が届いても二重に添付しないよう、同じアカウントでは1つずつ動かす
# (後のジョブは、取得元URLが添付済みのものと同じなら取りに行かない)
class AttachRemoteActorImagesJob < ApplicationJob
  queue_as :default
  limits_concurrency to: 1, key: ->(actor_id) { actor_id }, duration: 1.hour

  def perform(actor_id)
    actor = Actor.find_by(id: actor_id, local: false)
    return unless actor

    ActorCreationService.new.attach_remote_images(actor)
  end
end
