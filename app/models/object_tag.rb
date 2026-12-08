# frozen_string_literal: true

class ObjectTag < ApplicationRecord
  belongs_to :object, class_name: 'ActivityPubObject'
  belongs_to :tag

  after_create :increment_tag_usage
  # 日ごとの利用回数は、公開の投稿だけで数える(Mastodonの Trends::Tags#register と同じ)。
  # 認証の要らないタグのAPIに出るので、フォロワー限定・DMの投稿のタグを数えると、その使われ方が外から分かる
  after_create :record_tag_usage, if: :public_object?
  # 自分の投稿のタグが変わったら、プロフィールの注目のハッシュタグの件数・最終日時を数え直す
  after_create :refresh_featured_tag, if: :local_object?
  after_destroy :decrement_tag_usage
  after_destroy :refresh_featured_tag, if: :local_object?

  private

  def local_object?
    object&.local? || false
  end

  def public_object?
    object&.visibility == 'public'
  end

  def refresh_featured_tag
    FeaturedTag.refresh_for(object.actor_id, tag_id)
  end

  def increment_tag_usage
    tag.increment_usage!
  end

  def record_tag_usage
    TagUsageHistory.record_usage(tag, object&.actor_id)
  end

  def decrement_tag_usage
    tag.decrement_usage!
  end
end
