# frozen_string_literal: true

module Api
  module V1
    module Accounts
      # GET /api/v1/accounts/familiar_followers?id[]=…
      # 指定したアカウントごとに、こちらがフォローしていて、そのアカウントをフォローしている相手を返す
      # (Mastodonの Api::V1::Accounts::FamiliarFollowersController と同じ。自分自身を指定すれば、相互フォローの相手が返る)。
      # このサーバが知っているフォローは、こちらのユーザが関わるものだけなので、他サーバのアカウントでは空になる
      class FamiliarFollowersController < Api::BaseController
        include AccountSerializer

        before_action -> { doorkeeper_authorize! :read, :'read:follows' }
        before_action :require_user!

        def index
          accounts = Actor.where(id: Array(params[:id]).grep(String).map(&:to_i).uniq).to_a
          followers = familiar_followers(accounts.map(&:id))

          render json: accounts.map { |account|
            { id: account.id.to_s, accounts: followers.fetch(account.id, []).map { |follower| serialized_account(follower) } }
          }
        end

        private

        # { フォローされているアカウントのID => [こちらがフォローしていて、そのアカウントをフォローしている相手] }
        def familiar_followers(account_ids)
          followed_ids = current_user.follows.where(accepted: true).select(:target_actor_id)
          Follow.where(target_actor_id: account_ids, actor_id: followed_ids, accepted: true)
                .includes(actor: { avatar_attachment: :blob, header_attachment: :blob })
                .group_by(&:target_actor_id)
                .transform_values { |follows| follows.map(&:actor) }
        end
      end
    end
  end
end
