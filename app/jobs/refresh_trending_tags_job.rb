# frozen_string_literal: true

# トレンドのタグの集計(Tag.refresh_trending_ids。config/recurring.yml で1時間ごと)
class RefreshTrendingTagsJob < ApplicationJob
  queue_as :low_priority

  def perform
    Tag.refresh_trending_ids
  end
end
