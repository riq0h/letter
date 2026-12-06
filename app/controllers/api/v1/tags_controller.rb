# frozen_string_literal: true

module Api
  module V1
    class TagsController < Api::BaseController
      include SearchHashtagSerializer
      include HashtagHistoryBuilder

      before_action -> { doorkeeper_authorize! :follow, :write, :'write:follows' }, only: %i[follow unfollow]

      # GET /api/v1/tags/:id
      def show
        tag_name = normalize_tag_name(params[:id])
        tag = Tag.find_by(name: tag_name)

        if tag
          render json: serialized_hashtag_with_following(tag)
        else
          render json: serialized_unknown_tag(tag_name)
        end
      end

      # POST /api/v1/tags/:id/follow
      def follow
        return render_authentication_required unless current_user

        tag_name = normalize_tag_name(params[:id])
        tag = find_or_create_tag(tag_name)
        # タグの名前にならないもの(数字だけなど)は作れないので、Mastodonと同じく404にする
        return render_not_found('Tag') unless tag.persisted?

        # フォロー関係を作成（重複チェック付き）
        current_user.followed_tags.find_or_create_by(tag: tag)

        render json: serialized_hashtag_with_following(tag, following: true)
      end

      # POST /api/v1/tags/:id/unfollow
      def unfollow
        return render_authentication_required unless current_user

        tag_name = normalize_tag_name(params[:id])
        tag = Tag.find_by(name: tag_name)

        if tag
          # フォロー関係を削除
          current_user.followed_tags.where(tag: tag).destroy_all
          render json: serialized_hashtag_with_following(tag, following: false)
        else
          render json: serialized_unknown_tag(tag_name)
        end
      end

      private

      def normalize_tag_name(name)
        name.unicode_normalize(:nfkc).strip.downcase
      end

      def find_or_create_tag(tag_name)
        Tag.find_or_create_by(name: tag_name) do |tag|
          tag.usage_count = 0
        end
      end

      def serialized_hashtag_with_following(tag, following: nil)
        following = current_user.present? && current_user.followed_tags.exists?(tag: tag) if following.nil?
        serialized_tag(tag, following: following)
      end

      # このサーバにまだ無いタグ。保存はせず、同じ形で返す(Mastodonと同じ)
      def serialized_unknown_tag(tag_name)
        serialized_tag(Tag.new(name: tag_name), include_history: false, following: false)
      end
    end
  end
end
