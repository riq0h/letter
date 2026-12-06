# frozen_string_literal: true

module Api
  module V2
    module Filters
      # フィルタで隠す投稿を1つずつ扱う(Mastodonの Api::V2::Filters::StatusesController と同じ)
      class StatusesController < Api::BaseController
        include FilterSerializer

        before_action -> { doorkeeper_authorize! :read, :'read:filters' }, only: %i[index show]
        before_action -> { doorkeeper_authorize! :write, :'write:filters' }, except: %i[index show]
        before_action :require_user!
        before_action :set_filter_status, only: %i[show destroy]

        # GET /api/v2/filters/:filter_id/statuses
        def index
          filter = current_user.filters.find(params.expect(:filter_id))
          render json: filter.filter_statuses.map { |filter_status| serialized_filter_status(filter_status) }
        end

        # GET /api/v2/filters/statuses/:id
        def show
          render json: serialized_filter_status(@filter_status)
        end

        # POST /api/v2/filters/:filter_id/statuses
        # 知らない投稿は422
        def create
          filter_status = current_user.filters.find(params.expect(:filter_id)).filter_statuses.build(status_id: params[:status_id].to_s)

          if filter_status.save
            render json: serialized_filter_status(filter_status)
          else
            render_validation_error(filter_status)
          end
        rescue ActiveRecord::RecordNotUnique
          render_validation_error('Validation failed: Status has already been taken')
        end

        # DELETE /api/v2/filters/statuses/:id
        def destroy
          @filter_status.destroy!
          render_empty
        end

        private

        def set_filter_status
          @filter_status = FilterStatus.joins(:filter).where(filters: { actor_id: current_user.id }).find(params.expect(:id))
        end
      end
    end
  end
end
