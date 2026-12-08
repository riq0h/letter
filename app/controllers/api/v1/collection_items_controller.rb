# frozen_string_literal: true

module Api
  module V1
    # コレクションの項目(Mastodon 4.6の Api::V1::CollectionItemsController と同じ口)。letterではコレクションを
    # 作れないので、項目を足す・外すは分かる言葉で断る。載っている人が自分の項目を取り下げる(revoke)ことは
    # できる。同意を取り消し、コレクションの持ち主のサーバに伝える
    class CollectionItemsController < Api::BaseController
      before_action -> { doorkeeper_authorize! :write, :'write:collections' }
      before_action :require_user!

      # POST /api/v1/collections/:collection_id/items
      def create
        render_error(CollectionsController::UNSUPPORTED_MESSAGE)
      end

      # DELETE /api/v1/collections/:collection_id/items/:id
      def destroy
        render_error(CollectionsController::UNSUPPORTED_MESSAGE)
      end

      # POST /api/v1/collections/:collection_id/items/:id/revoke
      # 取り下げられるのは、載っている本人だけ(Mastodonの CollectionItemPolicy#revoke? と同じ)
      def revoke
        authorization = Collection.find(params.expect(:collection_id)).feature_authorizations.find(params.expect(:id))
        return render_error('This action is not allowed', :forbidden) unless authorization.actor_id == current_user.id

        authorization.revoke!
        head :ok
      end
    end
  end
end
