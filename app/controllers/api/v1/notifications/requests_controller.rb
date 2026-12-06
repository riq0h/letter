# frozen_string_literal: true

module Api
  module V1
    module Notifications
      # 通知の受け取りの申請(Mastodon 4.3以降のAPI)。letterは通知を絞らない(PoliciesController)ので、
      # 申請はいつも無い。一覧は空、個々の申請は404、まとめての操作は何もせずに成功を返す
      class RequestsController < Api::BaseController
        before_action -> { doorkeeper_authorize! :read, :'read:notifications' }, only: %i[index show merged]
        before_action -> { doorkeeper_authorize! :write, :'write:notifications' }, except: %i[index show merged]
        before_action :require_user!

        # GET /api/v1/notifications/requests
        def index
          render json: []
        end

        # GET /api/v1/notifications/requests/:id
        def show
          render_not_found('Notification request')
        end

        # POST /api/v1/notifications/requests/:id/accept
        def accept
          render_not_found('Notification request')
        end

        # POST /api/v1/notifications/requests/:id/dismiss
        def dismiss
          render_not_found('Notification request')
        end

        # POST /api/v1/notifications/requests/accept
        def accept_bulk
          render_empty
        end

        # POST /api/v1/notifications/requests/dismiss
        def dismiss_bulk
          render_empty
        end

        # GET /api/v1/notifications/requests/merged
        # 申請を受け入れたときの通知の取り込みが終わったか。取り込むものは無いので、いつも終わっている
        def merged
          render json: { merged: true }
        end
      end
    end
  end
end
