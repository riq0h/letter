# frozen_string_literal: true

class SessionsController < ApplicationController
  # ログインの試行回数の上限(Mastodonの rack-attack の throttle_login_attempts の2倍)。
  # 接続元ごとに5分で50回、ユーザ名ごとに1時間で50回。成功した試行も数える(Mastodonと同じ)。
  # ユーザ名が空の試行は、ユーザ名ごとには数えない(Mastodonと同じ)
  LOGIN_ATTEMPTS_PER_IP = 50
  LOGIN_ATTEMPTS_PER_USERNAME = 50

  # ログインの後は、OAuthの認可を経てアプリのredirect_uri(他のサイトやアプリ独自のスキーム)へ
  # 転送されることがある。form-action はフォーム送信後の転送にも効くので、この画面では指定しない
  content_security_policy { |policy| policy.form_action(false) }

  before_action :redirect_if_signed_in, only: %i[new create]
  rate_limit to: LOGIN_ATTEMPTS_PER_IP, within: 5.minutes, by: -> { throttleable_remote_ip },
             with: -> { too_many_attempts }, store: RateLimitStore, name: 'ip', only: :create
  rate_limit to: LOGIN_ATTEMPTS_PER_USERNAME, within: 1.hour, by: -> { params[:username].to_s.strip.downcase },
             with: -> { too_many_attempts }, store: RateLimitStore, name: 'username', only: :create,
             if: -> { params[:username].to_s.strip.present? }

  # GET /login
  def new
    # ログインフォーム表示
  end

  # POST /login
  def create
    actor = find_local_actor

    if actor
      auth_result = actor.authenticate(params[:password])

      if auth_result
        login_success(actor)
      else
        login_failure
      end
    else
      login_failure
    end
  end

  # DELETE /logout
  def destroy
    logout_user
    redirect_to root_path, notice: I18n.t('auth.logged_out')
  end

  private

  def find_local_actor
    username = params[:username]&.strip
    return nil if username.blank?

    Actor.local.where('LOWER(username) = LOWER(?)', username).first
  end

  def login_success(actor)
    login_user(actor)
    redirect_to_after_login
  end

  def login_failure
    Rails.logger.warn "⚠️ Login failure: username=#{params[:username]&.strip.inspect} ip=#{request.remote_ip}"
    flash.now[:alert] = I18n.t('auth.invalid_credentials')
    render :new, status: :unprocessable_content
  end

  def too_many_attempts
    Rails.logger.warn "⚠️ Login rate limited: username=#{params[:username]&.strip.inspect} ip=#{request.remote_ip}"
    flash.now[:alert] = I18n.t('auth.too_many_attempts')
    render :new, status: :too_many_requests
  end

  # IPv6は /64 ごとに数える(Mastodonの throttleable_remote_ip と同じ)
  def throttleable_remote_ip
    ip = IPAddr.new(request.remote_ip)
    (ip.ipv6? ? ip.mask(64) : ip).to_s
  rescue IPAddr::Error
    request.remote_ip.to_s
  end

  def login_user(actor)
    return_to = session[:return_to]
    reset_session
    session[:current_user_id] = actor.id
    session[:web_session_id] = WebSession.activate(actor)
    session[:return_to] = return_to if return_to
  end

  # ログインの記録を消すので、このCookieの複製も使えなくなる(Mastodonと同じ)
  def logout_user
    WebSession.deactivate(session[:web_session_id])
    reset_session
  end

  def redirect_to_after_login
    redirect_url = session.delete(:return_to) || config_path
    redirect_to redirect_url, notice: I18n.t('auth.logged_in')
  end

  def redirect_if_signed_in
    redirect_to config_path if user_signed_in?
  end
end
