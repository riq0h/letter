# frozen_string_literal: true

module Api
  module V1
    class InstanceController < Api::BaseController
      include VapidKeyHelper
      include AccountSerializer

      # GET /api/v1/instance/activity
      # 週ごとの、このサーバのアカウントが公開した投稿の数(Mastodonの Api::V1::Instances::ActivityController と同じく、
      # 他サーバから届いた投稿は数えない)。ログインの記録は持たないので、logins はその週に投稿したこのサーバの
      # アカウントの数にする
      def activity
        render json: Rails.cache.fetch('api:v1:instance:activity', expires_in: 30.minutes) {
          (0..11).map do |i|
            week_start = i.weeks.ago.beginning_of_week
            statuses = local_statuses_published_in(week_start..i.weeks.ago.end_of_week)

            {
              week: week_start.to_i.to_s,
              statuses: statuses.count.to_s,
              logins: statuses.distinct.count(:actor_id).to_s,
              registrations: '0'
            }
          end
        }
      end

      # GET /api/v1/instance/rules
      def rules
        render json: []
      end

      # GET /api/v1/instance/translation_languages
      # 翻訳できる言語の組。letter には翻訳が無いので、翻訳を設定していない Mastodon と同じ空のオブジェクト
      def translation_languages
        render json: {}
      end

      # GET /api/v1/instance/extended_description (Mastodon 4.0+)
      # クライアントのサーバ情報画面が参照する。説明文はinstanceエンドポイントと同じ設定値
      def extended_description
        config = InstanceConfig.find_by(config_key: 'instance_description')
        render json: {
          updated_at: (config&.updated_at || Time.current).iso8601,
          content: InstanceConfig.get('instance_description')
        }
      end

      # GET /api/v1/instance (DEPRECATED - use v2/instance instead)
      def show
        # 非推奨になった日をRFC 9745の形で示す(Mastodonの deprecate_api '2022-11-14' と同じ)。
        # 廃止の予定は無いので、Sunset は付けない(Mastodonと同じ)
        response.headers['Deprecation'] = "@#{Date.new(2022, 11, 14).to_datetime.to_i}"
        response.headers['Link'] = '</api/v2/instance>; rel="successor-version"'

        render json: Rails.cache.fetch('api:v1:instance', expires_in: 5.minutes) { instance_info }
      end

      private

      def instance_icon_url
        base_url = "#{Rails.application.config.activitypub.protocol}://#{Rails.application.config.activitypub.domain}"
        icon_path = Rails.public_path.join('instance.png')
        File.exist?(icon_path) ? "#{base_url}/instance.png" : nil
      end

      def instance_info
        local_domain = Rails.application.config.activitypub.domain

        {
          domain: local_domain,
          uri: local_domain,
          # 設定の値と、未設定のときの値は InstanceConfig.get が決める(v2・NodeInfo・画面と同じ)
          title: InstanceConfig.get('instance_name'),
          short_description: InstanceConfig.get('instance_description'),
          description: InstanceConfig.get('instance_description'),
          email: InstanceConfig.get('instance_contact_email'),
          version: InstanceConfig.api_version_string,
          urls: {
            streaming_api: "wss://#{local_domain}"
          },
          stats: {
            user_count: Actor.where(local: true).count,
            # 自分のサーバの投稿数(Mastodonと同じ)
            status_count: ActivityPubObject.local_status_count,
            domain_count: known_domain_count
          },
          languages: %w[ja en],
          registrations: false,
          approval_required: false,
          invites_enabled: false,
          configuration: {
            urls: {
              streaming: "wss://#{local_domain}"
            },
            accounts: {
              max_featured_tags: FeaturedTag::LIMIT,
              # Mastodon 4.6互換: プロフィール編集UIの文字数上限表示に使われる
              max_note_length: 500,
              max_display_name_length: 40,
              max_avatar_description_length: Actor::MAX_IMAGE_DESCRIPTION_LENGTH,
              max_header_description_length: Actor::MAX_IMAGE_DESCRIPTION_LENGTH
            },
            statuses: {
              max_characters: Rails.application.config.activitypub.character_limit,
              max_media_attachments: ActivityPubObject::MEDIA_ATTACHMENTS_LIMIT,
              characters_reserved_per_url: 23
            },
            # 受け付ける形式と大きさは、アップロードの検証と同じ値(v2と同じ)
            media_attachments: {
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
            }
          },
          thumbnail: instance_icon_url,
          vapid_public_key: vapid_public_key,
          # 連絡先のアカウントはv2と同じく管理者(Mastodonの contact_account)
          contact_account: contact_account,
          rules: []
        }
      end

      # 知っている他サーバのドメインの数。ブロックしたドメインは数えない(Mastodonの Instance.searchable と同じく、
      # ブロックしたドメインを外に知らせない)。ブロックが及ぶアカウントは covered_by_domain_block と同じく、
      # ハンドルのドメインかサーバのホストがブロックしたドメインのもの
      def known_domain_count
        Actor.where(local: false)
             .where.not(domain: Actor::INVALID_HANDLE_DOMAIN)
             .where('LOWER(actors.domain) NOT IN (SELECT domain_blocks.domain FROM domain_blocks)')
             .where('actors.server_host IS NULL OR actors.server_host NOT IN (SELECT domain_blocks.domain FROM domain_blocks)')
             .distinct.count(:domain)
      end

      def contact_account
        admin = Actor.where(local: true, admin: true).first
        admin && serialized_account(admin)
      end

      # その期間に公開した、このサーバの投稿。このサーバの投稿だけを持つ部分インデックスで数える
      # (プランナに任せると公開日時の索引で他サーバの投稿まで読む)
      def local_statuses_published_in(range)
        ActivityPubObject.from(Arel.sql('"objects" INDEXED BY "idx_objects_local_published_at"'))
                         .where(local: true, object_type: ActivityPubObject::LAST_STATUS_TYPES, published_at: range)
      end
    end
  end
end
