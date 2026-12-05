# frozen_string_literal: true

class PinnedStatus < ApplicationRecord
  belongs_to :actor
  belongs_to :object, class_name: 'ActivityPubObject', primary_key: :id

  validates :actor_id, uniqueness: { scope: :object_id }
  validates :position, presence: true, numericality: { greater_than_or_equal_to: 0 }

  scope :ordered, -> { order(position: :desc) }

  before_create :set_position
  after_create :send_add_activity, if: -> { actor.local? }
  after_destroy :send_remove_activity, if: -> { actor.local? }

  # 次に加えるピン留めの position。表示は position の大きい順なので、後から加わったピン留めほど前に出る
  # (Mastodon と同じ)。件数ではなく最大値から数えるので、途中の記録が消えていても重ならない
  def self.next_position_for(actor)
    (actor.pinned_statuses.maximum(:position) || -1) + 1
  end

  private

  def set_position
    return if position.present?

    self.position = self.class.next_position_for(actor)
  end

  def send_add_activity
    SendPinnedStatusAddJob.perform_later(actor.id, object.id)
  end

  def send_remove_activity
    SendPinnedStatusRemoveJob.perform_later(actor.id, object.id)
  end
end
