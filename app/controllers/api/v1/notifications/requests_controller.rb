# frozen_string_literal: true

module Api
  module V1
    module Notifications
      # 絞り込んだ通知のリクエスト(Mastodon 4.3以降のAPI)。方針(NotificationPolicy)で絞り込んだメンション・引用を、
      # 送り主ごとにまとめたもの。受け入れる(accept)と、その相手の絞り込まれた通知が通知の一覧に入り、以後は
      # 絞り込まない。消す(dismiss)と、その相手の絞り込まれた通知を消す
      class RequestsController < Api::BaseController
        include StatusSerializationHelper

        DEFAULT_LIMIT = 40
        # 1回に返す数の上限。Mastodonの80の2倍
        MAX_LIMIT = 160

        before_action -> { doorkeeper_authorize! :read, :'read:notifications' }, only: %i[index show merged]
        before_action -> { doorkeeper_authorize! :write, :'write:notifications' }, except: %i[index show merged]
        before_action :require_user!
        before_action :set_request, only: %i[show accept dismiss]

        # GET /api/v1/notifications/requests
        def index
          requests = load_requests
          add_requests_link(requests)
          render json: serialized_requests(requests)
        end

        # GET /api/v1/notifications/requests/:id
        def show
          render json: serialized_requests([@request]).first
        end

        # POST /api/v1/notifications/requests/:id/accept
        def accept
          @request.accept!
          render_empty
        end

        # POST /api/v1/notifications/requests/:id/dismiss
        def dismiss
          @request.dismiss!
          render_empty
        end

        # POST /api/v1/notifications/requests/accept
        def accept_bulk
          selected_requests.each(&:accept!)
          render_empty
        end

        # POST /api/v1/notifications/requests/dismiss
        def dismiss_bulk
          selected_requests.each(&:dismiss!)
          render_empty
        end

        # GET /api/v1/notifications/requests/merged
        # 受け入れたリクエストの通知が、通知の一覧に入り終えたか。letterは受け入れの応答を返す前に入れ終えるので、
        # いつも終わっている
        def merged
          render json: { merged: true }
        end

        private

        def set_request
          @request = current_user.notification_requests.find_by(id: params[:id])
          render_not_found('Notification request') unless @request
        end

        def selected_requests
          current_user.notification_requests.where(id: Array(params[:id]).map(&:to_s).uniq).to_a
        end

        # 新しい順に limit 件。min_id のときは、その直後から古い順に読んで新しい順に並べ直す
        def load_requests
          scope = current_user.notification_requests.includes(from_account: { avatar_attachment: :blob, header_attachment: :blob })
          scope = scope.where(id: ...params[:max_id].to_i) if params[:max_id].present?
          scope = scope.where('notification_requests.id > ?', params[:since_id].to_i) if params[:since_id].present?
          return scope.order(id: :desc).limit(limit_param).to_a if params[:min_id].blank?

          scope.where('notification_requests.id > ?', params[:min_id].to_i).order(id: :asc).limit(limit_param).to_a.reverse
        end

        def limit_param
          params[:limit].blank? ? DEFAULT_LIMIT : params[:limit].to_i.abs.clamp(1, MAX_LIMIT)
        end

        # Mastodonの NotificationRequest。last_status は、消えていれば null
        def serialized_requests(requests)
          statuses = ActivityPubObject.where(id: requests.filter_map(&:last_status_id))
                                      .includes(ActivityPubObject::STATUS_INCLUDES).index_by(&:id)
          preload_all_status_data(statuses.values)
          preload_account_data(requests.map(&:from_account).uniq(&:id))

          requests.map do |request|
            status = statuses[request.last_status_id]
            {
              id: request.id.to_s,
              created_at: request.created_at.iso8601,
              updated_at: request.updated_at.iso8601,
              notifications_count: request.notifications_count.to_s,
              account: serialized_account(request.from_account),
              last_status: status ? serialized_status(status) : nil
            }
          end
        end

        # 次のページ(max_id)は件数ちょうどまで読めたときだけ、新しい側(min_id)は返したものがあれば付ける
        def add_requests_link(requests)
          return if requests.empty?

          links = []
          links << %(<#{api_v1_notifications_requests_url(limit: limit_param, max_id: requests.last.id)}>; rel="next") if requests.size == limit_param
          links << %(<#{api_v1_notifications_requests_url(limit: limit_param, min_id: requests.first.id)}>; rel="prev")
          response.headers['Link'] = links.join(', ')
        end
      end
    end
  end
end
