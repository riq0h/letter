# frozen_string_literal: true

module Api
  module V1
    class TrendsController < Api::BaseController
      # 直近7日に他サーバの公開の投稿で使われたタグを、使ったアカウント数の多い順に返す(Tag.trending_ids)。
      # 集計は毎時のジョブが済ませておき、ここでは結果を読むだけにする(キャッシュが空のときだけ、Tag.trending_ids がその場で集計する)
      include TagSerializer

      before_action :doorkeeper_authorize!

      # GET /api/v1/trends
      def index
        # デフォルトではタグのトレンドを返す
        render_trending_tags
      end

      # GET /api/v1/trends/tags
      def tags
        render_trending_tags
      end

      # GET /api/v1/trends/statuses
      def statuses
        render json: []
      end

      # GET /api/v1/trends/links
      def links
        # letterでは外部リンクのトレンド機能は簡素化
        # 空配列を返す
        render json: []
      end

      private

      def render_trending_tags
        limit = [params[:limit].to_i, Tag::MAX_TRENDING].min
        limit = 10 if limit <= 0

        trending_tags = generate_trending_tags(limit)
        preload_hashtag_histories(trending_tags)
        render json: trending_tags.map { |tag| serialized_tag(tag, include_history: true) }
      end

      def generate_trending_tags(limit)
        ids = Tag.trending_ids.first(limit)
        tags = Tag.where(id: ids).index_by(&:id)
        ids.filter_map { |id| tags[id] }
      end
    end
  end
end
