# frozen_string_literal: true

module Api
  module V1
    class ScheduledStatusesController < Api::BaseController
      include ApiPagination
      include ScheduledStatusSerializer

      before_action -> { doorkeeper_authorize! :read, :'read:statuses' }, except: %i[update destroy]
      before_action -> { doorkeeper_authorize! :write, :'write:statuses' }, only: %i[update destroy]
      before_action :require_user!
      before_action :set_scheduled_status, only: %i[show update destroy]

      # GET /api/v1/scheduled_statuses
      def index
        scheduled_statuses = current_user.scheduled_statuses
                                         .pending
                                         .order(scheduled_at: :asc)

        scheduled_statuses = apply_collection_pagination(scheduled_statuses, 'scheduled_statuses')
        scheduled_statuses = scheduled_statuses.limit(limit_param)

        render json: scheduled_statuses.map { |scheduled_status| serialized_scheduled_status(scheduled_status) }
      end

      # GET /api/v1/scheduled_statuses/:id
      def show
        render json: serialized_scheduled_status(@scheduled_status)
      end

      # PUT /api/v1/scheduled_statuses/:id
      def update
        begin
          new_scheduled_at = Time.zone.parse(params[:scheduled_at])
        rescue ArgumentError, TypeError
          render_validation_failed('Invalid scheduled_at format')
          return
        end

        if @scheduled_status.update(scheduled_at: new_scheduled_at)
          render json: serialized_scheduled_status(@scheduled_status)
        else
          render json: {
            error: @scheduled_status.errors.full_messages.join(', ')
          }, status: :unprocessable_content
        end
      end

      # DELETE /api/v1/scheduled_statuses/:id
      def destroy
        @scheduled_status.destroy!
        head :ok
      end

      private

      def set_scheduled_status
        @scheduled_status = current_user.scheduled_statuses.find(params[:id])
      rescue ActiveRecord::RecordNotFound
        render_not_found('Scheduled status')
      end
    end
  end
end
