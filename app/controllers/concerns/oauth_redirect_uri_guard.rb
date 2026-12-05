# frozen_string_literal: true

# OAuthの認可(Doorkeeper::AuthorizationsController)で、スクリプトを実行できるスキームの
# redirect_uriへ送らないようにする。form_postの応答は、redirect_uriをactionにしたフォームを
# 自サーバのページで自動送信するため、javascript: などを通すとこのサーバのオリジンでスクリプトが動く
module OauthRedirectUriGuard
  extend ActiveSupport::Concern

  # Mastodonが登録を拒むスキームと同じ
  FORBIDDEN_SCHEMES = %w[data vbscript javascript].freeze

  included do
    before_action :reject_forbidden_redirect_uri
  end

  class << self
    def forbidden_scheme?(scheme)
      FORBIDDEN_SCHEMES.include?(scheme.to_s.downcase)
    end

    # ブラウザはURLの前後の空白・制御文字と、途中のタブ・改行を取り除いてから解釈するので、同じように扱う
    def forbidden_uri?(uri)
      normalized = uri.to_s.gsub(/[\t\n\r]/, '').sub(/\A[\x00-\x20]+/, '')
      forbidden_scheme?(normalized[/\A([a-z][a-z0-9+.-]*):/i, 1])
    end
  end

  private

  def reject_forbidden_redirect_uri
    return unless OauthRedirectUriGuard.forbidden_uri?(params[:redirect_uri])

    render plain: 'The redirect URI is not allowed.', status: :bad_request
  end
end
