# frozen_string_literal: true

module Api
  module V1
    class TagsController < Api::BaseController
      include TagSerializer

      before_action -> { doorkeeper_authorize! :follow, :write, :'write:follows' }, only: %i[follow unfollow]

      # GET /api/v1/tags/:id
      def show
        tag = Tag.find_normalized(params[:id])
        render json: tag ? serialized_tag(tag, following: following?(tag)) : unknown_tag
      end

      # POST /api/v1/tags/:id/follow
      def follow
        return render_authentication_required unless current_user

        tag = Tag.find_normalized(params[:id]) || Tag.find_or_create_by_display_name(params[:id])
        # タグの名前にならないもの(数字だけなど)は作れないので、Mastodonと同じく404にする
        return render_not_found('Tag') unless tag

        # フォロー関係を作成（重複チェック付き）
        current_user.followed_tags.find_or_create_by(tag: tag)

        render json: serialized_tag(tag, following: true)
      end

      # POST /api/v1/tags/:id/unfollow
      def unfollow
        return render_authentication_required unless current_user

        tag = Tag.find_normalized(params[:id])
        return render json: unknown_tag unless tag

        current_user.followed_tags.where(tag: tag).destroy_all
        # そのタグで入った投稿をホームから外す(Mastodonの TagUnmergeWorker と同じ)
        HomeFeedManager.unmerge_tag(tag.id)
        render json: serialized_tag(tag, following: false)
      end

      private

      def following?(tag)
        current_user.present? && current_user.followed_tags.exists?(tag: tag)
      end

      # このサーバにまだ無いタグ。保存はせず、正規化した名前で同じ形にして返す(Mastodonと同じ)
      def unknown_tag
        serialized_tag(Tag.new(name: Tag.normalize(params[:id])), include_history: false, following: false)
      end
    end
  end
end
