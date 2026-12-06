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
        mutes = paginate_by_id(current_user.mutes.includes(:target_actor), limit_param(DEFAULT_ACCOUNTS_LIMIT))
        render json: mutes.map { |mute| serialized_account(mute.target_actor) }
      end
    end
  end
end
