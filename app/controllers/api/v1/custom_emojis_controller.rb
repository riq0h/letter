# frozen_string_literal: true

module Api
  module V1
    class CustomEmojisController < Api::BaseController
      # Mastodon API準拠 - カスタム絵文字一覧取得
      # GET /api/v1/custom_emojis
      # 返すのは、このサーバの有効な絵文字のうち、ピッカーに出すもの(Mastodonの CustomEmoji.listed と同じ)
      def index
        render json: Rails.cache.fetch(CustomEmoji::API_CACHE_KEY, expires_in: 1.hour) {
          CustomEmoji.local.enabled.visible.alphabetical.includes(image_attachment: :blob).map(&:to_activitypub)
        }
      end
    end
  end
end
