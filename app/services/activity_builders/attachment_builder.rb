# frozen_string_literal: true

module ActivityBuilders
  class AttachmentBuilder
    def initialize(object)
      @object = object
    end

    def build
      @object.ordered_media_attachments.map do |attachment|
        data = {
          'type' => 'Document',
          'mediaType' => attachment.content_type,
          'url' => attachment.url,
          # 代替テキストが無ければnameを付けない(ファイル名を代替テキストとして送らない。Mastodonと同じ)
          'name' => attachment.description.presence,
          # 寸法が分からないときは載せない(値が無ければ載せないのはMastodonと同じ。0で保存された添付も分からないものとして扱う)
          'width' => known_dimension(attachment.width),
          'height' => known_dimension(attachment.height),
          'blurhash' => attachment.blurhash
        }

        # focalPoint（注目点座標）があれば追加
        focal_point = extract_focal_point(attachment)
        data['focalPoint'] = focal_point if focal_point

        data.compact
      end
    end

    private

    def known_dimension(value)
      value if value.to_i.positive?
    end

    def extract_focal_point(attachment)
      return nil if attachment.metadata.blank?

      parsed = attachment.metadata.is_a?(String) ? JSON.parse(attachment.metadata) : attachment.metadata
      focus_x = parsed['focus_x'] || parsed['focusX']
      focus_y = parsed['focus_y'] || parsed['focusY']

      return nil unless focus_x && focus_y

      [focus_x.to_f, focus_y.to_f]
    rescue JSON::ParserError
      nil
    end
  end
end
