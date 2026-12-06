# frozen_string_literal: true

# リレーを消す。購読中なら先にやめ(Undo Followを送る)、そのリレーから届いた投稿の印を区切って外してから、
# リレーの記録を消す。受け取った投稿が多いリレーでも、書き込みのロックを長く握らない
class DestroyRelayJob < ApplicationJob
  queue_as :low_priority

  def perform(relay_id)
    relay = Relay.find_by(id: relay_id)
    return unless relay

    # 相手への送信は、消すトランザクションの外で行う
    RelayUnfollowService.new.call(relay) if relay.accepted? || relay.pending?
    relay.release_objects_in_batches
    relay.destroy!
  end
end
