# frozen_string_literal: true

# 取得した文書を、ActivityPubの文書として受け入れてよいContent-Typeか
# (Mastodonの valid_activitypub_content_type? と同じ判定)。
# 利用者がJSONを置けるホスト(application/json や text/plain で返すもの)から、
# そのホストのアクターや投稿を名乗る文書を取り込まないため
module ActivityPubContentType
  module_function

  ACTIVITY_STREAMS_PROFILE = 'https://www.w3.org/ns/activitystreams'

  # application/activity+json、または profile に ActivityStreams を含む application/ld+json。
  # charset などのパラメータは付いていてよい。profile は空白区切りの複数のURIでもよい
  def acceptable?(content_type)
    media_type, *parameters = content_type.to_s.split(';').map(&:strip)

    case media_type.to_s.downcase
    when 'application/activity+json'
      true
    when 'application/ld+json'
      parameters.any? { |parameter| activity_streams_profile?(parameter) }
    else
      false
    end
  end

  def activity_streams_profile?(parameter)
    name, value = parameter.split('=', 2)
    return false unless name.to_s.strip.casecmp?('profile') && value

    value.strip.delete_prefix('"').delete_suffix('"').split.include?(ACTIVITY_STREAMS_PROFILE)
  end
end
