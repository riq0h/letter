# frozen_string_literal: true

module ActivityBuilders
  class VoteActivityBuilder
    def initialize(activity)
      @activity = activity
    end

    # 宛先(to)は、活動(Create)と投票(Note)の両方に投票の作者を入れる(MastodonのActivityPub::VoteSerializerと同じ)
    def build
      vote_data = parse_vote_data
      poll_author = target_actor_ap_id

      {
        '@context' => Rails.application.config.activitypub.context_url,
        'id' => @activity.ap_id,
        'type' => 'Create',
        'actor' => @activity.actor.ap_id,
        'to' => poll_author,
        'published' => @activity.published_at.iso8601,
        'object' => {
          'type' => 'Note',
          'id' => "#{@activity.ap_id}/vote",
          'attributedTo' => @activity.actor.ap_id,
          'name' => vote_data['vote_name'],
          'inReplyTo' => @activity.target_ap_id,
          'to' => poll_author
        }
      }
    end

    private

    def parse_vote_data
      return {} unless @activity.raw_data

      if @activity.raw_data.is_a?(String)
        JSON.parse(@activity.raw_data)
      else
        @activity.raw_data
      end
    rescue JSON::ParserError
      {}
    end

    def target_actor_ap_id
      target_object = ActivityPubObject.find_by(ap_id: @activity.target_ap_id)
      target_object&.actor&.ap_id
    end
  end
end
