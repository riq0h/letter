# frozen_string_literal: true

module Api
  module V1
    # 年間のまとめ(Mastodonの Api::V1::AnnualReportsController と同じ口)。letter はまとめを作らないので、
    # まとめが無く、作る対象にもならないときの Mastodon と同じ答えを返す
    class AnnualReportsController < Api::BaseController
      before_action -> { doorkeeper_authorize! :read, :'read:accounts' }, except: %i[read generate]
      before_action -> { doorkeeper_authorize! :write, :'write:accounts' }, only: %i[read generate]
      before_action :require_user!

      # GET /api/v1/annual_reports
      def index
        render json: { annual_reports: [], accounts: [], statuses: [] }
      end

      # GET /api/v1/annual_reports/:id
      def show
        render_not_found
      end

      # POST /api/v1/annual_reports/:id/read
      def read
        render_not_found
      end

      # GET /api/v1/annual_reports/:id/state
      def state
        render json: { state: 'ineligible' }
      end

      # POST /api/v1/annual_reports/:id/generate
      # 募集している年(/api/v2/instance の wrapstodon)が無いので、Mastodonと同じく何もせずに空の応答
      def generate
        render_empty
      end
    end
  end
end
