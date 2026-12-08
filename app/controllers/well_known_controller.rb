# frozen_string_literal: true

class WellKnownController < ApplicationController
  include UrlBuildable

  skip_before_action :verify_authenticity_token

  # GET /.well-known/webfinger
  # RFC 7033 WebFinger実装
  def webfinger
    resource = params[:resource]

    return render_webfinger_error('Missing resource parameter') if resource.blank?

    actor = find_actor_by_resource(resource)

    return render_webfinger_error('Actor not found') unless actor

    render json: build_webfinger_response(actor),
           content_type: 'application/jrd+json; charset=utf-8'
  end

  # GET /.well-known/host-meta
  # RFC 6415 Host Metadata実装
  def host_meta
    render xml: build_host_meta_response,
           content_type: 'application/xrd+xml; charset=utf-8'
  end

  # GET /.well-known/nodeinfo
  # NodeInfo Discovery実装
  def nodeinfo
    render json: build_nodeinfo_discovery_response,
           content_type: 'application/json; charset=utf-8'
  end

  # GET /.well-known/oauth-authorization-server
  # OAuthの認可サーバの情報(RFC 8414。Mastodonの OAuthMetadataPresenter と同じ)。クライアントは
  # code_challenge_methods_supported を見て、ログインにPKCEを使うかを決める。
  # OpenID Connectの userinfo と、登録の画面を開く prompt は無いので載せない
  def oauth_authorization_server
    render json: build_oauth_metadata, content_type: 'application/json; charset=utf-8'
  end

  private

  def build_oauth_metadata
    doorkeeper = Doorkeeper.configuration
    grant_types = doorkeeper.grant_flows.dup
    grant_types << 'refresh_token' if doorkeeper.refresh_token_enabled?

    {
      issuer: "#{base_url}/",
      authorization_endpoint: "#{base_url}/oauth/authorize",
      token_endpoint: "#{base_url}/oauth/token",
      revocation_endpoint: "#{base_url}/oauth/revoke",
      scopes_supported: doorkeeper.scopes.to_a,
      response_types_supported: doorkeeper.authorization_response_types,
      grant_types_supported: grant_types,
      token_endpoint_auth_methods_supported: %w[client_secret_basic client_secret_post],
      code_challenge_methods_supported: doorkeeper.pkce_code_challenge_methods_supported,
      # RFC 7591の登録の口ではないので、Mastodonと同じく標準外の名前で知らせる
      app_registration_endpoint: "#{base_url}/api/v1/apps"
    }
  end

  # acct:ユーザ名@ドメイン(acct: は省いてもよい)か、アカウントのURL。どちらも大文字小文字を区別しない
  # (MastodonのWebfingerResourceと同じ)
  def find_actor_by_resource(resource)
    case resource
    when /\Ahttps?:\/\//i
      find_actor_by_url(resource)
    when /@/
      find_actor_by_acct(resource)
    end
  end

  def find_actor_by_acct(resource)
    username, domain = parse_acct_resource(resource)
    return nil unless domain_matches?(domain)

    find_local_actor(username)
  end

  def parse_acct_resource(resource)
    identifier = AccountIdentifier.new_from_acct_uri(resource)
    identifier ? [identifier.username, identifier.domain] : []
  end

  # アカウントのURL(/users/ユーザ名 か /@ユーザ名)。読めないURLは見つからないものとして扱う
  def find_actor_by_url(resource)
    uri = URI.parse(resource)
    return nil unless host_matches?(uri.host)

    username = uri.path.to_s[/\A\/(?:users\/|@)([A-Za-z0-9_.-]+)\/?\z/, 1]
    username && find_local_actor(username)
  rescue URI::InvalidURIError
    nil
  end

  def find_local_actor(username)
    return nil if username.blank?

    Actor.local.find_by(username: username) || Actor.local.where('LOWER(username) = ?', username.downcase).first
  end

  def domain_matches?(domain)
    return false if domain.blank?

    request_domain = request&.host
    config_domain = Rails.application.config.activitypub.domain
    [request_domain, config_domain].compact.any? { |candidate| candidate.casecmp?(domain) }
  end

  def host_matches?(host)
    return false if host.blank?

    request_host = request&.host
    config_host = Rails.application.config.activitypub.domain.split(':').first
    [request_host, config_host].compact.any? { |candidate| candidate.casecmp?(host) }
  end

  def build_webfinger_response(actor)
    domain = Rails.application.config.activitypub.domain
    actor_url = "#{base_url}/users/#{actor.username}"
    # Webのプロフィールのページ(Mastodonと同じく、aliasesとprofile-pageにはこのURLを載せる)
    profile_url = "#{base_url}/@#{actor.username}"
    subject = "acct:#{actor.username}@#{domain}"

    {
      subject: subject,
      aliases: [
        profile_url,
        actor_url
      ],
      properties: {
        'http://schema.org/name' => actor.display_name || actor.username,
        'http://ostatus.org/schema/1.0/domain' => domain
      },
      links: [
        {
          rel: 'self',
          type: 'application/activity+json',
          href: actor_url
        },
        {
          rel: 'self',
          type: 'application/ld+json; profile="https://www.w3.org/ns/activitystreams"',
          href: actor_url
        },
        {
          rel: 'http://webfinger.net/rel/profile-page',
          type: 'text/html',
          href: profile_url
        },
        # 他サーバのページの「フォロー」「ブースト」などから、こちらで開く口(/authorize_interaction)。
        # OStatusの subscribe と、FEP-3b86(Activity Intents)の Object(どの操作にも使う汎用の口)。
        # FEP-3b86 の Create(本文を渡して投稿画面を開く)は、受ける画面が無いので載せない
        {
          rel: 'http://ostatus.org/schema/1.0/subscribe',
          template: "#{base_url}/authorize_interaction?uri={uri}"
        },
        {
          rel: 'https://w3id.org/fep/3b86/Object',
          template: "#{base_url}/authorize_interaction?uri={object}"
        },
        {
          rel: 'http://webfinger.net/rel/avatar',
          type: avatar_content_type(actor),
          href: actor.avatar_url
        }.compact_blank
      ].compact
    }
  end

  # 保存したアバターの形式。アバターが無いときに出す既定の画像はPNG
  def avatar_content_type(actor)
    return 'image/png' unless actor.avatar.attached?

    actor.avatar.blob&.content_type.presence
  end

  def build_host_meta_response
    <<~XML
      <?xml version="1.0" encoding="UTF-8"?>
      <XRD xmlns="http://docs.oasis-open.org/ns/xri/xrd-1.0">
        <Link rel="lrdd" template="#{base_url}/.well-known/webfinger?resource={uri}"/>
      </XRD>
    XML
  end

  def build_nodeinfo_discovery_response
    {
      links: [
        {
          rel: 'http://nodeinfo.diaspora.software/ns/schema/2.1',
          href: "#{base_url}/nodeinfo/2.1"
        }
      ]
    }
  end

  def base_url
    @base_url ||= build_url_from_config
  end

  def render_webfinger_error(message)
    render json: { error: message },
           status: :not_found,
           content_type: 'application/jrd+json; charset=utf-8'
  end
end
