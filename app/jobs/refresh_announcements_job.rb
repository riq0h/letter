# frozen_string_literal: true

# お知らせ(Announcement)を見直す。残す期間を過ぎたお知らせを消し、購読を申し込んでから返事の無いまま
# 日がたったリレーを知らせる。返事を待つ期間を過ぎてから、お知らせを残す期間のうちに申し込んだリレーだけを
# 見るので、消したお知らせを同じ申し込みについてもう一度出すことはない
class RefreshAnnouncementsJob < ApplicationJob
  queue_as :low_priority

  def perform
    Announcement.remove(Announcement.expired)

    waited = Announcement::RELAY_UNANSWERED_AFTER
    Relay.pending.where(followed_at: (waited + Announcement::RETENTION).ago..waited.ago).find_each do |relay|
      Announcement.relay_unanswered(relay)
    end
  end
end
