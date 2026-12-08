# frozen_string_literal: true

module Api
  module V1
    # 自分が載っている他の人のコレクション(Mastodon 4.6の Api::V1::InCollectionsController と同じ)。
    # 同意して載っているもの(Collection)を、同意した順に返す。見られるのは本人だけ
    class InCollectionsController < Api::BaseController
      include CollectionSerializer

      DEFAULT_LIMIT = 40
      # 1回で返す数の上限。Mastodonは既定の2倍(80)。その2倍
      MAX_LIMIT = 160

      before_action -> { authorize_if_got_token! :read, :'read:collections' }
      before_action :require_user!

      # GET /api/v1/accounts/:account_id/in_collections
      def index
        account = Actor.find(params.expect(:account_id))
        return render_error('This action is not allowed', :forbidden) unless account.id == current_user.id

        collections = featured_in.offset(offset_param).limit(limit_param).includes(collection: :feature_authorizations).map(&:collection)
        add_offset_links(collections.size)
        render json: { collections: collections.map { |collection| serialized_collection(collection) } }
      end

      private

      # 同意の記録のうち、コレクションを保存してあるもの
      def featured_in
        current_user.feature_authorizations.where.not(collection_id: nil).order(:id)
      end

      def offset_param
        params[:offset].to_i.clamp(0, nil)
      end

      def limit_param
        params[:limit].blank? ? DEFAULT_LIMIT : params[:limit].to_i.clamp(1, MAX_LIMIT)
      end

      # 次(続きがあるとき)・前(先頭でないとき)のページのLink。位置は offset で表す(Mastodonと同じ)
      def add_offset_links(size)
        links = []
        links << %(<#{offset_url(offset_param + limit_param)}>; rel="next") if offset_param + size < featured_in.count
        links << %(<#{offset_url([offset_param - limit_param, 0].max)}>; rel="prev") if offset_param.positive?
        response.headers['Link'] = links.join(', ') if links.any?
      end

      def offset_url(offset)
        "#{request.base_url}#{request.path}?#{{ limit: limit_param, offset: offset }.to_query}"
      end
    end
  end
end
