# frozen_string_literal: true

module Api
  module V1
    module Announcements
      # お知らせへのリアクション。お知らせはサーバの出来事から作るもので、リアクションは受け付けない。
      # Mastodonでリアクションを止めたとき(DISABLE_ANNOUNCEMENT_REACTIONS)と同じく、400で断る
      class ReactionsController < Api::BaseController
        before_action -> { doorkeeper_authorize! :write, :'write:favourites' }

        # PUT /api/v1/announcements/:announcement_id/reactions/:id
        def update
          render_reactions_disabled
        end

        # DELETE /api/v1/announcements/:announcement_id/reactions/:id
        def destroy
          render_reactions_disabled
        end

        private

        def render_reactions_disabled
          render json: { error: 'Emoji reactions are currently not supported on this server' }, status: :bad_request
        end
      end
    end
  end
end
