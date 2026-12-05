# frozen_string_literal: true

# 他サーバから届いたピン留めの追加(Add)のうち、まだ手元に無い投稿を取りに行き、ピン留めとして記録する。
# 受信の処理の中で相手のサーバへ取りに行くと、その間受信のスレッドが塞がるので、ジョブで行う。
# 本人の投稿か(DMでないか)は、取得した文書で確かめる(FeaturedCollectionFetcher#add_pin)
class FetchPinnedStatusJob < ApplicationJob
  queue_as :default

  def perform(actor_id, uri)
    actor = Actor.find_by(id: actor_id)
    return if actor.nil? || actor.local?

    FeaturedCollectionFetcher.new.add_pin(actor, uri)
  end
end
