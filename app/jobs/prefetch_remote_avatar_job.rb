# frozen_string_literal: true

# アバター未取り込みのリモートアクターについて、元のURLに届くかを確かめるジョブ。
# 届かなければ、ActorImageProcessor#check_remote_avatar がアクターを取得し直すジョブ(RefreshRemoteActorJob)を積む。
# 投稿を受信したとき(ActorImageProcessor#enqueue_avatar_prefetch)と、表示のときに確かめた結果が無いか
# 古かったとき(ActorImageProcessor#avatar_url)に積まれる。表示の処理は相手のサーバへ問い合わせない
class PrefetchRemoteAvatarJob < ApplicationJob
  queue_as :media

  def perform(actor_id)
    actor = Actor.find_by(id: actor_id, local: false)
    return if actor.nil? || actor.avatar.attached?

    ActorImageProcessor.new(actor).check_remote_avatar
  end
end
