# frozen_string_literal: true

module Api
  module V1
    class FiltersController < Api::BaseController
      include FilterSerializer

      before_action -> { doorkeeper_authorize! :read, :'read:filters' }, only: %i[index show]
      before_action -> { doorkeeper_authorize! :write, :'write:filters' }, except: %i[index show]
      before_action :require_user!
      before_action :set_filter, only: %i[show update destroy]
      before_action :convert_expires_in, only: %i[create update]

      # GET /api/v1/filters
      # 期限の過ぎたフィルタも返す(Mastodonと同じ。クライアントで確かめて消せる)
      def index
        filters = current_user.filters.includes(:filter_keywords, :filter_statuses).recent
        render json: filters.map { |filter| serialized_filter(filter) }
      end

      # GET /api/v1/filters/:id
      def show
        render json: serialized_filter(@filter)
      end

      # POST /api/v1/filters
      # フィルタとキーワードを1つのトランザクションで保存する(MastodonのApi::V2::FiltersControllerと同じ)
      def create
        filter = current_user.filters.build(filter_params)
        save_filter(filter)
      end

      # PUT /api/v1/filters/:id
      # 送られた項目だけを変える。キーワードは keywords_attributes で、idで指したものを変え、_destroyが真のものを
      # 消し、idの無いものを足す(Mastodonと同じ)。どれかが保存できなければ、何も変えない
      def update
        @filter.assign_attributes(filter_params)
        save_filter(@filter)
      end

      # DELETE /api/v1/filters/:id
      def destroy
        @filter.destroy
        render json: {}
      end

      private

      # 期限は、Mastodonと同じく今からの秒数(expires_in)で受け取り、期限の日時(expires_at)にする。
      # 空なら期限を外す。送られなければ変えない
      def convert_expires_in
        return unless params.key?(:expires_in)

        params[:expires_at] = params[:expires_in].present? ? params[:expires_in].to_i.seconds.from_now : nil
      end

      def set_filter
        @filter = current_user.filters.find(params[:id])
      rescue ActiveRecord::RecordNotFound
        render_not_found('Filter')
      end

      def filter_params
        params.permit(:title, :expires_at, :filter_action)
      end

      # 文脈とキーワードを当ててから保存する。キーワードのidがこのフィルタのものでなければ、
      # 当てるときにActiveRecord::RecordNotFoundになり、404を返す(Mastodonと同じ)
      def save_filter(filter)
        filter.context = params[:context] if params[:context].present?
        keywords = keywords_attributes
        filter.filter_keywords_attributes = keywords if keywords

        if filter.save
          render json: serialized_filter(filter.reload)
        else
          render_validation_error(filter)
        end
      rescue ActiveRecord::RecordNotUnique
        # キーワードの一意索引に当たった(同時に届いた別の更新が、同じキーワードを先に保存したときなど)。
        # 保存はすべて巻き戻っている
        render_validation_error('Keyword has already been taken')
      end

      # キーワードの指定。配列でも、添字をキーにしたハッシュ(keywords_attributes[0][keyword]=…)でもよい
      def keywords_attributes
        params.permit(keywords_attributes: %i[id keyword whole_word _destroy])[:keywords_attributes]
      end
    end
  end
end
