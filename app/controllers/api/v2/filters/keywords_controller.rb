# frozen_string_literal: true

module Api
  module V2
    module Filters
      # フィルタのキーワードを1つずつ扱う(Mastodonの Api::V2::Filters::KeywordsController と同じ)
      class KeywordsController < Api::BaseController
        include FilterSerializer

        before_action -> { doorkeeper_authorize! :read, :'read:filters' }, only: %i[index show]
        before_action -> { doorkeeper_authorize! :write, :'write:filters' }, except: %i[index show]
        before_action :require_user!
        before_action :set_keyword, only: %i[show update destroy]

        # GET /api/v2/filters/:filter_id/keywords
        def index
          filter = current_user.filters.find(params.expect(:filter_id))
          render json: filter.filter_keywords.map { |keyword| serialized_filter_keyword(keyword) }
        end

        # GET /api/v2/filters/keywords/:id
        def show
          render json: serialized_filter_keyword(@keyword)
        end

        # POST /api/v2/filters/:filter_id/keywords
        def create
          keyword = current_user.filters.find(params.expect(:filter_id)).filter_keywords.build(keyword_params)
          save_keyword(keyword)
        end

        # PUT /api/v2/filters/keywords/:id
        def update
          @keyword.assign_attributes(keyword_params)
          save_keyword(@keyword)
        end

        # DELETE /api/v2/filters/keywords/:id
        def destroy
          @keyword.destroy!
          render_empty
        end

        private

        def set_keyword
          @keyword = FilterKeyword.joins(:filter).where(filters: { actor_id: current_user.id }).find(params.expect(:id))
        end

        def keyword_params
          params.permit(:keyword, :whole_word)
        end

        def save_keyword(keyword)
          if keyword.save
            render json: serialized_filter_keyword(keyword)
          else
            render_validation_error(keyword)
          end
        rescue ActiveRecord::RecordNotUnique
          # 同じフィルタに同じキーワードは2つ持てない(データベースの一意索引)
          render_validation_error('Validation failed: Keyword has already been taken')
        end
      end
    end
  end
end
