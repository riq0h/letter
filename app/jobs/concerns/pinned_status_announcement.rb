# frozen_string_literal: true

# 投稿をピン留めした・外したことを、フォロワーのサーバへ知らせるジョブに共通の処理。
# ピン留めはAdd、外すときはRemoveを、アカウントのピン留めのコレクション(featured)を対象にして送る
module PinnedStatusAnnouncement
  extend ActiveSupport::Concern

  included do
    include ActivityDistribution

    queue_as :default
  end

  def perform(actor_id, object_id)
    actor = Actor.find_by(id: actor_id)
    object = ActivityPubObject.find_by(id: object_id)

    return unless actor&.local?
    return unless object

    distribute_activity(build_pin_activity(actor, object), actor)
  end

  private

  def build_pin_activity(actor, object)
    type = self.class::ACTIVITY_TYPE
    {
      '@context' => Rails.application.config.activitypub.context_url,
      'id' => "#{actor.ap_id}##{type.downcase}-#{object.id}-#{Time.current.to_i}",
      'type' => type,
      'actor' => actor.ap_id,
      'object' => object.ap_id,
      'target' => actor.featured_url,
      'published' => Time.current.iso8601
    }
  end
end
