# frozen_string_literal: true

module Api
  module V1
    # プロフィールでおすすめするアカウント(Mastodonの endorsements。古い名前は pin)。
    # letterにはこの機能が無いので、一覧はいつも空で、おすすめに加えることはできない
    class EndorsementsController < Api::BaseController
      include RelationshipSerializer

      UNSUPPORTED_MESSAGE = 'letter ではプロフィールでのおすすめを使えません'

      before_action -> { doorkeeper_authorize! :read, :'read:accounts' }, only: [:index]
      before_action -> { authorize_if_got_token! :read, :'read:accounts' }, only: [:account_index]
      before_action -> { doorkeeper_authorize! :write, :'write:accounts' }, except: %i[index account_index]
      before_action :require_user!, except: [:account_index]
      before_action :set_account, except: [:index]

      # GET /api/v1/endorsements
      def index
        render json: []
      end

      # GET /api/v1/accounts/:id/endorsements
      def account_index
        render json: []
      end

      # POST /api/v1/accounts/:id/endorse (pin)
      def create
        render_error(UNSUPPORTED_MESSAGE)
      end

      # POST /api/v1/accounts/:id/unendorse (unpin)
      # おすすめに加えていないので、外すものは無い。今の関係を返す(Mastodonと同じ形)
      def destroy
        render json: serialized_relationship(@account)
      end

      private

      def set_account
        @account = Actor.find(params.expect(:id))
      end
    end
  end
end
