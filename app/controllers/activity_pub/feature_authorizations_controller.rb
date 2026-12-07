# frozen_string_literal: true

module ActivityPub
  class FeatureAuthorizationsController < ApplicationController
    # コレクションに載せた側のサーバと、そのコレクションを読むほかのサーバは、承認(Accept)のresultに示した
    # このURLを取得して同意を確かめる。取り消した同意(記録が無い)には404を返す
    # (MastodonのActivityPub::FeatureAuthorizationsControllerと同じ)
    def show
      authorization = FeatureAuthorization.find_by(ap_id: "#{Rails.application.config.activitypub.base_url}/feature_auth/#{params[:id]}")
      return head :not_found unless authorization

      render json: authorization.to_activitypub, content_type: 'application/activity+json; charset=utf-8'
    end
  end
end
