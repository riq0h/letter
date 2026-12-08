# frozen_string_literal: true

module Api
  module V2
    class InstanceController < Api::BaseController
      include VapidKeyHelper
      include AccountSerializer

      # GET /api/v2/instance
      def show
        render json: Rails.cache.fetch('api:v2:instance', expires_in: 5.minutes) { instance_v2_serializer }
      end

      private

      def instance_v2_serializer
        {
          domain: Rails.application.config.activitypub.domain,
          # 設定の値と、未設定のときの値は InstanceConfig.get が決める(v1・NodeInfo・画面と同じ)
          title: InstanceConfig.get('instance_name'),
          version: InstanceConfig.api_version_string,
          source_url: InstanceConfig::REPOSITORY_URL,
          description: InstanceConfig.get('instance_description'),
          usage: usage_stats,
          thumbnail: {
            url: instance_icon_url,
            blurhash: nil,
            versions: {}
          },
          languages: %w[ja en],
          configuration: configuration_data,
          registrations: {
            enabled: false,
            approval_required: false,
            message: nil
          },
          contact: contact_info,
          rules: [],
          # Mastodon 5.0 の api_versions。クライアントは 7・9・10 などで機能を出し分ける。letter に無い機能
          # (コレクションを作る・おすすめ・年間のまとめなど)は、空の一覧か分かる言葉の422で断る
          api_versions: {
            mastodon: InstanceConfig::MASTODON_API_VERSION
          },
          # 年間のまとめ(#Wrapstodon)を作れる年。letter は作らないので、募集していないときの Mastodon と同じ null
          wrapstodon: nil
        }
      end

      def usage_stats
        {
          users: {
            active_month: Actor.where(local: true).count
          }
        }
      end

      def configuration_data
        {
          urls: {
            streaming: "wss://#{Rails.application.config.activitypub.domain}"
          },
          # 鍵が無ければnull。鍵として読めない文字列を返すと、クライアントが購読を試みて失敗する
          vapid: {
            public_key: vapid_public_key
          },
          accounts: {
            max_featured_tags: FeaturedTag::LIMIT,
            # Mastodon 4.6互換: プロフィール編集UIの文字数上限表示に使われる
            max_note_length: 500,
            max_display_name_length: 40,
            # 補足情報の数と、名前・値の長さ。update_credentials と設定画面が受け付ける上限と同じ値
            max_profile_fields: ProfileFields::MAX_FIELDS,
            profile_field_name_limit: ProfileFields::MAX_CHARACTERS,
            profile_field_value_limit: ProfileFields::MAX_CHARACTERS,
            max_avatar_description_length: Actor::MAX_IMAGE_DESCRIPTION_LENGTH,
            max_header_description_length: Actor::MAX_IMAGE_DESCRIPTION_LENGTH
          },
          statuses: {
            max_characters: Rails.application.config.activitypub.character_limit,
            max_media_attachments: ActivityPubObject::MEDIA_ATTACHMENTS_LIMIT,
            characters_reserved_per_url: 23
          },
          media_attachments: {
            # 代替テキストの長さ。クライアントは、この値が無いと短い既定値で入力を止める
            description_limit: MediaAttachment::MAX_DESCRIPTION_LENGTH,
            supported_mime_types: MediaAttachmentCreationService::ALLOWED_MIME_TYPES,
            image_size_limit: MediaAttachment::MAX_IMAGE_SIZE,
            image_matrix_limit: UploadedMediaSanitizer::MAX_IMAGE_PIXELS,
            video_size_limit: MediaAttachment::MAX_VIDEO_SIZE,
            video_frame_rate_limit: 60,
            video_matrix_limit: 2_304_000
          },
          polls: {
            max_options: Poll::MAX_OPTIONS,
            max_characters_per_option: Poll::MAX_OPTION_CHARS,
            min_expiration: Poll::MIN_EXPIRATION.to_i,
            max_expiration: Poll::MAX_EXPIRATION.to_i
          },
          # 投稿の翻訳。letter には無いので、翻訳を設定していない Mastodon と同じ答えにする
          translation: {
            enabled: false
          },
          # 公開・タグのタイムラインは、トークンが無くても読める(Mastodon 4.5の既定と同じ)
          timelines_access: {
            live_feeds: { local: 'public', remote: 'public' },
            hashtag_feeds: { local: 'public', remote: 'public' },
            trending_link_feeds: { local: 'public', remote: 'public' }
          }
        }
      end

      def contact_info
        admin_actor = Actor.where(local: true, admin: true).first
        return { email: InstanceConfig.get('instance_contact_email') } unless admin_actor

        {
          email: InstanceConfig.get('instance_contact_email'),
          account: serialized_account(admin_actor)
        }
      end

      def instance_icon_url
        base_url = "#{Rails.application.config.activitypub.protocol}://#{Rails.application.config.activitypub.domain}"
        icon_path = Rails.public_path.join('instance.png')
        File.exist?(icon_path) ? "#{base_url}/instance.png" : ''
      end
    end
  end
end
