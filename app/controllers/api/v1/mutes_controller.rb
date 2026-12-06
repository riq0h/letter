# frozen_string_literal: true

module Api
  module V1
    class MutesController < Api::BaseController
      include AccountSerializer
      include ApiPagination

      before_action -> { doorkeeper_authorize! :follow, :read, :'read:mutes' }
      before_action :require_user!
      after_action :insert_pagination_headers

      # GET /api/v1/mutes
      def index
        mutes = paginate_by_id(current_user.active_mutes.includes(:target_actor), limit_param(DEFAULT_ACCOUNTS_LIMIT))
        # 期限つきのミュートは、期限を mute_expires_at で返す(Mastodonの MutedAccount と同じ)
        render json: mutes.map { |mute| serialized_account(mute.target_actor).merge(mute_expires_at: mute.expires_at&.iso8601) }
      end
    end
  end
end
