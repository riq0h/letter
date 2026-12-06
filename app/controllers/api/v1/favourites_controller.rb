# frozen_string_literal: true

module Api
  module V1
    class FavouritesController < Api::BaseController
      include StatusSerializationHelper
      include ApiPagination

      before_action -> { doorkeeper_authorize! :read, :'read:favourites' }
      before_action :require_user!
      after_action :insert_pagination_headers

      # GET /api/v1/favourites
      def index
        favourites = paginate_by_id(
          current_user.favourites
                      .joins(:object)
                      .includes(object: [:actor, :media_attachments, :tags, :poll, { mentions: :actor }])
        )
        statuses = favourites.map(&:object)
        preload_all_status_data(statuses)
        render json: statuses.map { |status| serialized_status(status) }
      end
    end
  end
end
