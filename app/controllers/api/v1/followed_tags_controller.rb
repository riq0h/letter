# frozen_string_literal: true

module Api
  module V1
    class FollowedTagsController < Api::BaseController
      include TagSerializer
      include ApiPagination

      # 件数の既定(Mastodonの Api::V1::FollowedTagsController::TAGS_LIMIT と同じ)
      TAGS_LIMIT = 100

      before_action -> { doorkeeper_authorize! :follow, :read, :'read:follows' }
      before_action :require_user!
      after_action :insert_pagination_headers

      # GET /api/v1/followed_tags
      # フォローした新しい順に、フォローの記録のIDでページングして Link を付ける(Mastodonと同じ)
      def index
        followed_tags = paginate_by_id(current_user.followed_tags.includes(:tag), limit_param(TAGS_LIMIT))
        tags = followed_tags.map(&:tag)
        preload_hashtag_histories(tags)

        render json: tags.map { |tag| serialized_tag(tag, include_history: true).merge(following: true) }
      end
    end
  end
end
