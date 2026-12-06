# frozen_string_literal: true

# アバター未取り込みのリモートアクターについて、元URLに届くかを確かめるジョブ。
# 届かなければ、ActorImageProcessor#check_remote_avatar がアクターを取得し直すジョブ(RefreshRemoteActorJob)を積む。
# 投稿を受信したときと、まだ確かめていないアバターを表示したときに、
# ActorImageProcessor#enqueue_avatar_prefetch から積まれる
class PrefetchRemoteAvatarJob < ApplicationJob
  queue_as :media

  def perform(actor_id)
    actor = Actor.find_by(id: actor_id, local: false)
    return if actor.nil? || actor.avatar.attached?

    ActorImageProcessor.new(actor).check_remote_avatar
  end
end
