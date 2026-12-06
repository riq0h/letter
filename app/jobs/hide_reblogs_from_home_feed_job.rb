# frozen_string_literal: true

# ブーストを出さないようにした相手(follows.show_reblogs が偽)のブーストを、ホームから外す
class HideReblogsFromHomeFeedJob < ApplicationJob
  queue_as :default

  def perform(actor_id)
    HomeFeedManager.remove_reblogs_by_actor(actor_id)
  end
end
