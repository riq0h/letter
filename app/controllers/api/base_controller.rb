# frozen_string_literal: true

module Api
  class BaseController < ActionController::API
    include ActionController::Helpers
    include Doorkeeper::Rails::Helpers
    include ErrorResponseHelper

    before_action :set_cache_headers

    rescue_from ActiveRecord::RecordNotFound, with: :not_found

    protected

    def doorkeeper_unauthorized_render_options(*)
      { json: { error: 'This action requires authentication' } }
    end

    def doorkeeper_forbidden_render_options(*)
      { json: { error: 'This action is outside the authorized scopes' } }
    end

    def current_user
      return @current_user if defined?(@current_user)

      @current_user = Actor.find(doorkeeper_token.resource_owner_id) if doorkeeper_token
    rescue ActiveRecord::RecordNotFound
      @current_user = nil
    end

    def current_account
      current_user
    end

    def require_authenticated_user!
      render_authentication_required unless current_user
    end

    def require_user!
      if current_user && !current_user.local?
        render_local_only
      elsif !current_user
        render_authentication_required
      end
    end

    # 現在のリクエストが必要なOAuthスコープを持っているかチェック
    def doorkeeper_authorize!(*scopes)
      unless doorkeeper_token
        render_authentication_required
        return false
      end

      # トークンが必要なスコープを持っているかチェック
      if scopes.any?
        required_scopes = Doorkeeper::OAuth::Scopes.from_array(scopes)
        token_scopes = if doorkeeper_token.scopes.is_a?(Doorkeeper::OAuth::Scopes)
                         doorkeeper_token.scopes
                       else
                         Doorkeeper::OAuth::Scopes.from_string(doorkeeper_token.scopes)
                       end

        # 渡したスコープのどれか1つを持っていればよい(Doorkeeper・Mastodonと同じ)
        unless required_scopes.any? { |scope| token_scopes.include?(scope) }
          render json: {
            error: 'Insufficient scope',
            required_scopes: scopes
          }, status: :forbidden
          return false
        end
      end

      true
    end

    # トークンが送られてきたときだけスコープを確かめる。トークンなしでも見られるエンドポイントに使う
    # (Mastodonの Api::BaseController#authorize_if_got_token! に当たる。Authorizationヘッダが付いていれば、
    # 無効なトークンでも401を返す)
    def authorize_if_got_token!(*)
      doorkeeper_authorize!(*) if request.authorization.present? || doorkeeper_token
    end

    # 返すものの無い操作の応答。本文は空のJSON({})にする(Mastodonの render_empty と同じ)
    def render_empty
      render json: {}, status: :ok
    end

    # 真偽値のパラメータ。"true"・"1"・JSONの true などを真、"false"・"0" などを偽と読む
    # (Mastodonの Api::BaseController#truthy_param? と同じ)
    def truthy_param?(key)
      ActiveModel::Type::Boolean.new.cast(params[key]) == true
    end

    # 異なるトークン形式を処理するためDoorkeeperのトークンメソッドをオーバーライド
    def doorkeeper_token
      return @doorkeeper_token if defined?(@doorkeeper_token)

      @doorkeeper_token = find_access_token || nil
    end

    private

    def find_access_token
      token = if request.authorization.present?
                token_from_authorization_header
              elsif params[:access_token].present?
                token_from_params
              end

      # トークンの有効期限・失効チェック
      return nil if token && (token.expired? || token.revoked?)

      token
    end

    def token_from_authorization_header
      auth_header = request.authorization
      return unless auth_header&.match(/^Bearer\s+(.+)$/i)

      token_value = ::Regexp.last_match(1)
      ::Doorkeeper::AccessToken.find_by(token: token_value)
    end

    def token_from_params
      ::Doorkeeper::AccessToken.find_by(token: params[:access_token])
    end

    def set_cache_headers
      response.headers['Cache-Control'] = 'no-cache, no-store, max-age=0, must-revalidate'
    end

    def not_found
      render_not_found
    end

    def unprocessable_entity
      render_validation_failed
    end

    def too_many_requests
      render_rate_limited
    end
  end
end
