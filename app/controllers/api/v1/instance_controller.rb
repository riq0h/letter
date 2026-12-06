# frozen_string_literal: true

module Api
  module V1
    class InstanceController < Api::BaseController
      include VapidKeyHelper

      # GET /api/v1/instance/peers
      def peers
        render json: Rails.cache.fetch('api:v1:instance:peers', expires_in: 30.minutes) {
          Actor.where(local: false)
          .where.not(domain: nil)
               .distinct
               .pluck(:domain)
               .compact
        }
      end

      # GET /api/v1/instance/activity
      def activity
        render json: Rails.cache.fetch('api:v1:instance:activity', expires_in: 30.minutes) {
          (0..11).map do |i|
            week_start = i.weeks.ago.beginning_of_week
            week_end = i.weeks.ago.end_of_week

            statuses = ActivityPubObject.where(object_type: 'Note', created_at: week_start..week_end).count
            logins = Actor.where(local: true).count
            registrations = 0

            {
              week: week_start.to_i.to_s,
              statuses: statuses.to_s,
              logins: logins.to_s,
              registrations: registrations.to_s
            }
          end
        }
      end

      # GET /api/v1/instance/rules
      def rules
        render json: []
      end

      # GET /api/v1/instance/extended_description (Mastodon 4.0+)
      # クライアントのサーバ情報画面が参照する。説明文はinstanceエンドポイントと同じ設定値
      def extended_description
        config = InstanceConfig.find_by(config_key: 'instance_description')
        render json: {
          updated_at: (config&.updated_at || Time.current).iso8601,
          content: InstanceConfig.get('instance_description') || ''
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
          title: InstanceConfig.get('instance_name') || 'letter',
          short_description: InstanceConfig.get('instance_description') || 'General Letter Publication System based on ActivityPub',
          description: InstanceConfig.get('instance_description') || 'General Letter Publication System based on ActivityPub',
          email: InstanceConfig.get('instance_contact_email') || Rails.application.config.instance_contact_email || '',
          # クライアントはこの文字列でAPI機能を出し分ける(4.5未満だと引用UI等が無効化される)。
          # 4.5互換API(公式引用・grouped notifications等)を実装しているため4.5.0を名乗る
          version: '4.5.0 (compatible; letter 0.1)',
          urls: {
            streaming_api: "wss://#{local_domain}"
          },
          stats: {
            user_count: Actor.where(local: true).count,
            # Mastodonの定義どおりローカル投稿数(以前は受信分を含む全Note=100万件超を
            # キャッシュ切れのたびに数え、8〜12秒かかっていた)
            status_count: ActivityPubObject.where(local: true, object_type: 'Note').count,
            domain_count: Actor.where(local: false).distinct.count(:domain)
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
              max_featured_tags: 0,
              # Mastodon 4.6互換: プロフィール編集UIの文字数上限表示に使われる
              max_note_length: 500,
              max_display_name_length: 30
            },
            statuses: {
              max_characters: Rails.application.config.activitypub.character_limit,
              max_media_attachments: 16,
              characters_reserved_per_url: 23
            },
            media_attachments: {
              supported_mime_types: [
                'image/jpeg',
                'image/png',
                'image/gif',
                'image/webp',
                'video/mp4',
                'video/webm'
              ],
              image_size_limit: 52_428_800, # 50MB
              image_matrix_limit: 16_777_216,
              video_size_limit: 524_288_000, # 500MB
              video_frame_rate_limit: 60,
              video_matrix_limit: 2_304_000
            },
            polls: {
              max_options: 4,
              max_characters_per_option: 50,
              min_expiration: 300,
              max_expiration: 2_629_746
            }
          },
          thumbnail: instance_icon_url,
          vapid_public_key: vapid_public_key,
          contact_account: nil,
          rules: []
        }
      end
    end
  end
end
