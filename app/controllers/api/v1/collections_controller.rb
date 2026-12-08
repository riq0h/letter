# frozen_string_literal: true

module Api
  module V1
    # コレクション(Mastodon 4.6の Api::V1::CollectionsController と同じ口)。letterではコレクションを作れないので、
    # 返せるのは、他サーバの人のコレクションのうち、このサーバのアカウントが同意して載っているもの(Collection)
    # だけ。作る・編集する・消すは、分かる言葉で断る
    class CollectionsController < Api::BaseController
      include AccountSerializer
      include CollectionSerializer
      include OffsetPagination

      UNSUPPORTED_MESSAGE = 'letter ではコレクションを作れません'

      before_action -> { authorize_if_got_token! :read, :'read:collections' }, only: %i[index show]
      before_action -> { doorkeeper_authorize! :write, :'write:collections' }, only: %i[create update destroy]
      before_action :require_user!, only: %i[create update destroy]

      # GET /api/v1/accounts/:account_id/collections
      # そのアカウントのコレクションのうち、このサーバが持っていて、持ち主が見つけてもらえるようにしているもの
      # (discoverable)を新しい順に返す(Mastodonと同じ)。このサーバのアカウントはコレクションを持たないので空。
      # 凍結したアカウントは見つからない扱い(Mastodonの Account.without_suspended と同じ)。見る人をブロックして
      # いるアカウントのものは返さない(Mastodonの AccountPolicy#index_collections? と同じ)
      def index
        @account = Actor.where(suspended: [false, nil]).find(params.expect(:account_id))
        return render json: { collections: [] } if @account.blocking?(current_user)

        collections = paginate_by_offset(account_collections.includes(:feature_authorizations))
        render json: { collections: collections.map { |collection| serialized_collection(collection) } }
      end

      # GET /api/v1/collections/:id
      # コレクションと、持ち主・載っている人のアカウント(Mastodonの CollectionWithAccounts)
      def show
        collection = Collection.includes(:account, feature_authorizations: :actor).find(params.expect(:id))
        # 持ち主が使えないアカウントか、見る人をブロックしているなら見せない(Mastodonの CollectionPolicy#show? と同じ)
        owner = collection.account
        return render_error('This action is not allowed', :forbidden) if owner.suspended? || owner.blocking?(current_user)

        accounts = [collection.account] + collection.feature_authorizations.sort_by(&:id).map(&:actor)
        render json: { collection: serialized_collection(collection), accounts: accounts.map { |account| serialized_account(account) } }
      end

      # POST /api/v1/collections
      def create
        render_error(UNSUPPORTED_MESSAGE)
      end

      # PATCH・PUT /api/v1/collections/:id
      def update
        render_error(UNSUPPORTED_MESSAGE)
      end

      # DELETE /api/v1/collections/:id
      def destroy
        render_error(UNSUPPORTED_MESSAGE)
      end

      private

      def account_collections
        Collection.where(account: @account, discoverable: true).order(created_at: :desc, id: :desc)
      end
    end
  end
end
