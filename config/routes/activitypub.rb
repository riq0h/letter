# frozen_string_literal: true

# ActivityPub連合関連ルート
Rails.application.routes.draw do
  # ActivityPub Inbox
  post '/users/:username/inbox', to: 'inbox#create', as: :user_inbox

  # ActivityPub Outbox
  get '/users/:username/outbox', to: 'outbox#show', as: :user_outbox

  # ActivityPubアクタープロフィール
  get '/users/:username', to: 'actors#show', as: :user_actor

  # WebFinger discovery
  get '/.well-known/webfinger', to: 'well_known#webfinger'
  get '/.well-known/host-meta', to: 'well_known#host_meta'
  get '/.well-known/nodeinfo', to: 'well_known#nodeinfo'
  # OAuthの認可サーバの情報(RFC 8414)
  get '/.well-known/oauth-authorization-server', to: 'well_known#oauth_authorization_server'

  # NodeInfo
  get '/nodeinfo/2.0', to: 'nodeinfo#show', defaults: { version: '2.0' }
  get '/nodeinfo/2.1', to: 'nodeinfo#show', defaults: { version: '2.1' }

  # FEP-7888: 会話contextコレクション
  get '/contexts/:id', to: 'contexts#show', as: :context_collection

  # ActivityPubアクティビティエンドポイント
  get '/users/:username/followers', to: 'followers#show'
  get '/users/:username/following', to: 'following#show'
  get '/users/:username/collections/featured', to: 'featured#show'
  get '/users/:username/collections/tags', to: 'featured#tags'

  # ActivityPubオブジェクトエンドポイント
  get '/users/:username/posts/:id', to: 'objects#show'
  get '/users/:username/posts/:id/likes', to: 'objects#likes'
  get '/users/:username/posts/:id/shares', to: 'objects#shares'
  get '/users/:username/posts/:id/replies', to: 'objects#replies'
  # ap_id が https://<ドメイン>/<数字> の形の投稿
  get '/:id', to: 'objects#show_by_root_id', constraints: { id: /\d{10,}/ }
  get '/activities/:id', to: 'activities#show'
  get '/emojis/:shortcode', to: 'emojis#show'

  # Shared inbox
  post '/inbox', to: 'shared_inboxes#create'
end
