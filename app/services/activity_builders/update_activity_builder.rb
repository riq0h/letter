# frozen_string_literal: true

module ActivityBuilders
  # 投稿の編集(Update)を組み立てる。宛先は投稿と同じ
  class UpdateActivityBuilder
    def initialize(activity)
      @activity = activity
    end

    def build
      object = @activity.object
      unless object
        Rails.logger.warn "⚠️ Update activity #{@activity.id} has no object"
        return SimpleActivityBuilder.new(@activity).build
      end

      audience = AudienceBuilder.new(object)
      {
        '@context' => ActivityPubObjectSerializer::POST_CONTEXT,
        'id' => @activity.ap_id,
        'type' => 'Update',
        'actor' => @activity.actor.ap_id,
        'published' => @activity.published_at.iso8601,
        'object' => object.to_activitypub,
        'to' => audience.build(:to),
        'cc' => audience.build(:cc)
      }
    end
  end
end
