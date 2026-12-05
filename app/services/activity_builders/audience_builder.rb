# frozen_string_literal: true

module ActivityBuilders
  class AudienceBuilder
    def initialize(object)
      @object = object
    end

    def build(type)
      case @object.visibility
      when 'public'
        build_public_audience(type)
      when 'unlisted'
        build_unlisted_audience(type)
      when 'private'
        build_followers_audience(type)
      when 'direct'
        build_direct_audience(type)
      else
        []
      end
    end

    private

    # 公開・未収載・フォロワー限定の投稿も、メンションした相手をccに入れる(Mastodonの TagManager#cc と同じ)。
    # 宛先を見て受け取るか・見せるかを決める実装では、宛先にいない相手には届かない・読めないため
    def build_public_audience(type)
      case type
      when :to
        [Rails.application.config.activitypub.public_collection_url]
      when :cc
        [@object.actor.followers_url] + mentioned_audience
      end
    end

    def build_unlisted_audience(type)
      case type
      when :to
        [@object.actor.followers_url]
      when :cc
        [Rails.application.config.activitypub.public_collection_url] + mentioned_audience
      end
    end

    def build_followers_audience(type)
      case type
      when :to
        [@object.actor.followers_url]
      when :cc
        mentioned_audience
      end
    end

    def build_direct_audience(type)
      case type
      when :to
        mentioned_audience
      when :cc
        []
      end
    end

    # メンションした相手。グループなら、そのフォロワーにも届くようにフォロワーのコレクションも加える
    # (Mastodonの TagManager と同じ)。メンションを持たないもの(QuotePostなど)では空
    def mentioned_audience
      return [] unless @object.respond_to?(:mentioned_actors)

      @object.mentioned_actors.each_with_object([]) do |actor, audience|
        audience << actor.ap_id
        audience << actor.followers_url if actor.actor_type == 'Group'
      end.compact.uniq
    end
  end
end
