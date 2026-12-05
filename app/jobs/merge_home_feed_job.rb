# frozen_string_literal: true

# フォローした相手の最近の投稿とブーストを、ホームに入れる(Mastodonの MergeWorker と同じ)
class MergeHomeFeedJob < ApplicationJob
  queue_as :default

  def perform(actor_id)
    HomeFeedManager.merge_actor(actor_id)
  end
end
