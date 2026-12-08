# frozen_string_literal: true

module ActivityBuilders
  class AnnounceActivityBuilder
    # Announceの公開範囲。ブーストの記録があればその公開範囲(Reblog#effective_visibility)。
    # 記録が無ければ、元の投稿が公開・未収載なら公開、そうでなければフォロワー限定
    def self.visibility_for(activity, target_object)
      return 'public' unless target_object

      reblog = Reblog.find_by(actor_id: activity.actor_id, object_id: target_object.id)
      return reblog.effective_visibility if reblog

      target_object.publicly_accessible? ? 'public' : 'private'
    end

    def initialize(activity)
      @activity = activity
    end

    def build
      target_object = ActivityPubObject.find_by(ap_id: @activity.target_ap_id)

      build_announce_data_structure(target_object)
    end

    private

    def build_announce_data_structure(target_object)
      to_list, cc_list, tag_list = build_announce_lists(target_object)

      {
        '@context' => Rails.application.config.activitypub.context_url,
        'id' => @activity.ap_id,
        'type' => 'Announce',
        'actor' => @activity.actor.ap_id,
        'object' => @activity.target_ap_id,
        'published' => @activity.published_at.iso8601,
        'to' => to_list,
        'cc' => cc_list,
        'tag' => tag_list
      }
    end

    # 宛先はブーストの公開範囲で決める(MastodonのActivityPub::TagManager#to・#ccと同じ)。
    # 公開はPublic宛てでフォロワーにも、未収載はフォロワー宛てでPublicにも、フォロワー限定はフォロワーだけに宛てる
    def build_announce_lists(target_object)
      public_collection = Rails.application.config.activitypub.public_collection_url
      followers = @activity.actor.followers_url
      to_list, cc_list = case self.class.visibility_for(@activity, target_object)
                         when 'public' then [[public_collection], [followers]]
                         when 'unlisted' then [[followers], [public_collection]]
                         else [[followers], []]
                         end
      tag_list = []

      if should_add_mention?(target_object)
        cc_list << target_object.actor.ap_id
        tag_list << build_mention_tag(target_object.actor)
      end

      [to_list, cc_list, tag_list]
    end

    def should_add_mention?(target_object)
      target_object&.actor
    end

    def build_mention_tag(actor)
      domain = actor.domain || Rails.application.config.activitypub.domain
      {
        'type' => 'Mention',
        'href' => actor.ap_id,
        'name' => "@#{actor.username}@#{domain}"
      }
    end
  end
end
