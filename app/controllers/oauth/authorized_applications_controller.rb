# frozen_string_literal: true

module Oauth
  class AuthorizedApplicationsController < Doorkeeper::AuthorizedApplicationsController
    # アプリの連携を取り消すときは、そのアプリのトークンのプッシュ通知の購読も消す(Mastodonと同じ)。
    # 開いているストリーミングの接続は、トークンの失効を見たStreaming::Hubが切る
    def destroy
      tokens = Doorkeeper::AccessToken.where(application_id: params[:id], resource_owner_id: current_resource_owner.id)
      WebPushSubscription.where(access_token_id: tokens.select(:id)).delete_all

      super
    end
  end
end
