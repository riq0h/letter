# frozen_string_literal: true

module ActivityBuilders
  class TagBuilder
    def initialize(object)
      @object = object
    end

    def build
      hashtag_tags + mention_tags + emoji_tags
    end

    # 投稿とアカウントのtagに載せるEmoji。idは /emojis/:shortcode で同じ内容を返す(EmojisController)。
    # 画像の型は、保存した画像があればその型にし、画像の型と分からなければ載せない
    def self.emoji_tag(emoji)
      {
        'type' => 'Emoji',
        'id' => "#{Rails.application.config.activitypub.base_url}/emojis/#{emoji.shortcode}",
        'name' => ":#{emoji.shortcode}:",
        'icon' => {
          'type' => 'Image',
          'mediaType' => emoji_media_type(emoji),
          'url' => emoji.image_url
        }.compact
      }
    end

    def self.emoji_media_type(emoji)
      return unless emoji.image.attached?

      content_type = emoji.image.blob.content_type.to_s
      content_type if content_type.start_with?('image/')
    end

    private

    def hashtag_tags
      @object.tags.map do |tag|
        {
          'type' => 'Hashtag',
          # 本文のタグのリンクと同じく、名前はURLに使える形にして入れる(日本語のタグなど)
          'href' => "#{Rails.application.config.activitypub.base_url}/tags/#{ERB::Util.url_encode(tag.name)}",
          'name' => "##{tag.display_name || tag.name}"
        }
      end
    end

    def mention_tags
      @object.mentions.includes(:actor).map do |mention|
        mention_name = if mention.actor.local?
                         "@#{mention.actor.username}"
                       else
                         "@#{mention.actor.username}@#{mention.actor.domain}"
                       end

        {
          'type' => 'Mention',
          'href' => mention.actor.ap_id,
          'name' => mention_name
        }
      end
    end

    def emoji_tags
      return [] if @object.content.blank?

      EmojiPresenter.extract_emojis_from(@object.content).map { |emoji| self.class.emoji_tag(emoji) }
    end
  end
end
