# frozen_string_literal: true

# 期限を過ぎたミュートを消す(Mastodonの DeleteMuteWorker にあたる)。
# 期限を延ばしたり無期限に変えたりしたミュートは、期限を過ぎていないので消さない
class DeleteExpiredMutesJob < ApplicationJob
  queue_as :default

  def perform
    Mute.expired.find_each(&:destroy)
  end
end
