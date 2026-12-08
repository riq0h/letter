# frozen_string_literal: true

module Api
  module V1
    # 自分が載っている他の人のコレクション(Mastodon 4.6の Api::V1::InCollectionsController と同じ)。
    # 同意して載っているもの(Collection)を、同意した順に返す。見られるのは本人だけ
    class InCollectionsController < Api::BaseController
      include CollectionSerializer
      include OffsetPagination

      before_action -> { authorize_if_got_token! :read, :'read:collections' }
      before_action :require_user!

      # GET /api/v1/accounts/:account_id/in_collections
      def index
        account = Actor.find(params.expect(:account_id))
        return render_error('This action is not allowed', :forbidden) unless account.id == current_user.id

        collections = paginate_by_offset(featured_in.includes(collection: :feature_authorizations)).map(&:collection)
        render json: { collections: collections.map { |collection| serialized_collection(collection) } }
      end

      private

      # 同意の記録のうち、コレクションを保存してあるもの
      def featured_in
        current_user.feature_authorizations.where.not(collection_id: nil).order(:id)
      end
    end
  end
end
