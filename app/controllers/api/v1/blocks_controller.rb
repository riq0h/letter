# frozen_string_literal: true

module Api
  module V1
    class BlocksController < Api::BaseController
      include AccountSerializer
      include ApiPagination

      before_action -> { doorkeeper_authorize! :follow, :read, :'read:blocks' }
      before_action :require_user!
      after_action :insert_pagination_headers

      # GET /api/v1/blocks
      def index
        blocks = paginate_by_id(current_user.blocks.includes(:target_actor), limit_param(DEFAULT_ACCOUNTS_LIMIT))
        render json: blocks.map { |block| serialized_account(block.target_actor) }
      end
    end
  end
end
