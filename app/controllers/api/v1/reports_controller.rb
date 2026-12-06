# frozen_string_literal: true

module Api
  module V1
    class ReportsController < Api::BaseController
      before_action -> { doorkeeper_authorize! :write, :'write:reports' }
      before_action :require_user!

      # POST /api/v1/reports
      def create
        # letterは1人で使うサーバなので、通報機能は持たない。
        # 互換性のためにエラーの応答を返す
        render_not_implemented('Reporting')
      end
    end
  end
end
