# frozen_string_literal: true

class FeaturedTag < ApplicationRecord
  # 1つのアカウントが注目できるハッシュタグの数。Mastodon(FeaturedTag::LIMIT)は10。その2倍。
  # instance API の max_featured_tags もこの値を返す
  LIMIT = 20

  belongs_to :actor
  belongs_to :tag

  validates :actor_id, uniqueness: { scope: :tag_id }
  validate :validate_featured_tags_limit, on: :create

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

  # 上限に達していれば作らない(Mastodonの FeaturedTag#validate_featured_tags_limit と同じく、このサーバのアカウントだけ)
  def validate_featured_tags_limit
    return unless actor&.local?

    errors.add(:base, "You can feature up to #{LIMIT} hashtags") if actor.featured_tags.count >= LIMIT
  end

  def tagged_statuses
    ActivityPubObject.where(actor_id: actor_id, object_type: %w[Note Question], visibility: %w[public unlisted])
                     .where(id: ObjectTag.where(tag_id: tag_id).select(:object_id))
  end
end
