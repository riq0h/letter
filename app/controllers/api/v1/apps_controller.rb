# frozen_string_literal: true

module Api
  module V1
    class AppsController < Api::BaseController
      include VapidKeyHelper

      before_action :doorkeeper_authorize!, only: [:verify_credentials]

      # POST /api/v1/apps
      # 新しいアプリケーションを登録
      def create
        @application = ::Doorkeeper::Application.new(application_params)

        if @application.save
          render json: serialized_application(@application), status: :created
        else
          render_validation_error(@application)
        end
      end

      # GET /api/v1/apps/verify_credentials
      # アプリケーション認証情報を検証
      def verify_credentials
        render json: serialized_credential_application(doorkeeper_token.application)
      end

      private

      # redirect_uris は文字列(改行区切りで複数)でも文字列の配列でもよい(Mastodonと同じ)。
      # 配列は、Doorkeeperが改行でつないで保存する
      def application_params
        permitted = params.permit(:client_name, :scopes, :website, :redirect_uris, redirect_uris: [])
        client_name = permitted[:client_name]
        redirect_uris = permitted[:redirect_uris]
        redirect_uris = redirect_uris.compact_blank if redirect_uris.is_a?(Array)

        raise ActionController::ParameterMissing, 'client_name and redirect_uris are required' if client_name.blank? || redirect_uris.blank?

        {
          name: client_name,
          redirect_uri: redirect_uris,
          scopes: permitted[:scopes] || 'read',
          website: permitted[:website]
        }
      end

      # 登録したアプリ(MastodonのCredentialApplication)。client_secret は無期限(client_secret_expires_at が0)
      def serialized_application(application)
        serialized_credential_application(application).merge(
          client_id: application.uid,
          client_secret: application.secret,
          client_secret_expires_at: 0
        )
      end

      # verify_credentials用: client_secretを含めない(MastodonのApplication)。
      # vapid_key はMastodonが返さなくなった古い項目で、古いクライアントのために残す。鍵が無ければnull
      def serialized_credential_application(application)
        {
          id: application.id.to_s,
          name: application.name,
          website: application.website.presence,
          scopes: application.scopes.to_a,
          redirect_uris: application.redirect_uri.to_s.split,
          redirect_uri: application.redirect_uri,
          vapid_key: vapid_public_key
        }
      end
    end
  end
end
