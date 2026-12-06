# frozen_string_literal: true

module Api
  module V1
    class PreferencesController < Api::BaseController
      # Mastodon本来の形(キー名に:を含む)。クライアントは投稿の既定値をここから読む
      STANDARD_KEYS = %w[posting:default:visibility posting:default:sensitive posting:default:language
                         posting:default:quote_policy reading:expand:media reading:expand:spoilers
                         reading:autoplay:gifs].freeze

      before_action -> { doorkeeper_authorize! :read, :'read:accounts' }
      before_action :require_user!

      # GET /api/v1/preferences
      def show
        render json: mastodon_preferences
      end

      private

      def mastodon_preferences
        prefs = current_user.preferences
        STANDARD_KEYS.index_with { |key| prefs[key] }.merge(legacy_preferences(prefs))
      end

      def legacy_preferences(prefs)
        {
          default_privacy: prefs['posting:default:visibility'] || 'public',
          default_sensitive: prefs['posting:default:sensitive'] || false,
          default_language: prefs['posting:default:language'] || Rails.application.config.activitypub.default_locale,
          expand_spoilers: prefs['reading:expand:spoilers'] || false,
          use_blurhash: preference(prefs, 'web:use_blurhash', true),
          use_pending_items: prefs['web:use_pending_items'] || false,
          trends: preference(prefs, 'web:trends', true),
          crop_images: false,
          disable_swiping: false,
          always_send_emails: false,
          unfollow_modal: false,
          boost_modal: false,
          delete_modal: false,
          reduce_motion: false,
          system_font_ui: false,
          advanced_layout: prefs['web:advanced_layout'] || false,
          auto_play_gif: preference(prefs, 'reading:autoplay:gifs', true),
          auto_play: 'default',
          display_media: prefs['reading:expand:media'] || 'default',
          show_application: true,
          theme: 'default',
          aggregate_reblogs: true
        }
      end

      # 設定が無い(nil)ときだけ既定値にする。false に設定された値はそのまま返す
      def preference(prefs, key, default)
        value = prefs[key]
        value.nil? ? default : value
      end
    end
  end
end
