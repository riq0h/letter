# frozen_string_literal: true

class FeaturedTag < ApplicationRecord
  belongs_to :actor
  belongs_to :tag

  validates :actor_id, uniqueness: { scope: :tag_id }

  scope :recent, -> { order(updated_at: :desc) }

  delegate :name, to: :tag

  # 投稿にタグが付いた・外れたときに、そのアカウントがそのタグを注目していれば件数と最終日時を数え直す
  def self.refresh_for(actor_id, tag_id)
    where(actor_id: actor_id, tag_id: tag_id).find_each(&:reset_data!)
  end

  # 件数と最終日時を数え直す。数えるのは公開・未収載の投稿だけ(Mastodonの FeaturedTag#reset_data と同じ)
  def reset_data!
    statuses = tagged_statuses
    update!(statuses_count: statuses.count, last_status_at: statuses.maximum(:published_at))
  end

  private

  def tagged_statuses
    ActivityPubObject.where(actor_id: actor_id, object_type: %w[Note Question], visibility: %w[public unlisted])
                     .where(id: ObjectTag.where(tag_id: tag_id).select(:object_id))
  end
end
