# frozen_string_literal: true

module Api
  module V2
    class SuggestionsController < Api::BaseController
      # GET /api/v2/suggestions
      def index
        # 1人で使うサーバなので、おすすめのアカウントは出さない
        render json: []
      end
    end
  end
end
