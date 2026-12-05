# frozen_string_literal: true

module Api
  module V1
    class FollowRequestsController < Api::BaseController
      include AccountSerializer
      include RelationshipSerializer

      before_action -> { doorkeeper_authorize! :follow, :read, :'read:follows' }, only: [:index]
      before_action -> { doorkeeper_authorize! :follow, :write, :'write:follows' }, except: [:index]
      before_action :require_user!
      before_action :set_follow_request, only: %i[authorize reject]

      # GET /api/v1/follow_requests
      def index
        follow_requests = Follow.where(target_actor: current_user, accepted: false)
                                .includes(:actor)
                                .order(created_at: :desc)

        accounts = follow_requests.map { |follow| serialized_account(follow.actor) }
        render json: accounts
      end

      # POST /api/v1/follow_requests/:id/authorize
      # 承認するとAcceptを送り、follow_request の通知を follow の通知に置き換える(Mastodonと同じ)
      def authorize
        @follow_request.accept!
        remove_follow_request_notification
        Notification.create_follow_notification(@follow_request)

        render json: serialized_relationship(@follow_request.actor)
      end

      # POST /api/v1/follow_requests/:id/reject
      def reject
        remove_follow_request_notification
        @follow_request.reject!

        render json: serialized_relationship(@follow_request.actor)
      end

      private

      # :id はリクエストした人のアカウントのID(Mastodonと同じ)
      def set_follow_request
        @follow_request = Follow.where(target_actor: current_user, accepted: false)
                                .find_by(actor_id: params[:id])

        return if @follow_request

        render_not_found('Follow request')
      end

      def remove_follow_request_notification
        Notification.where(account: current_user, notification_type: 'follow_request', activity_type: 'Follow',
                           activity_id: @follow_request.id.to_s).delete_all
      end
    end
  end
end
