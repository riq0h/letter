# frozen_string_literal: true

# フロントエンド表示関連ルート
Rails.application.routes.draw do
  # ホームページ
  root 'home#index'

  # RSS/Atom feeds
  # 形式はAcceptヘッダーでなくURLの拡張子で決める(ブラウザで開いてもフィードを返す)
  get '/@:username.rss', to: 'feeds#user', format: false, defaults: { format: 'rss' }
  get '/@:username/tagged/:tag.rss', to: 'feeds#user_tagged', format: false, defaults: { format: 'rss' }
  get '/local.atom', to: 'feeds#local', format: false, defaults: { format: 'atom' }

  # ユーザプロフィール
  get '/@:username', to: 'profiles#show', as: :profile
  # 個別投稿表示
  get '/@:username/:id', to: 'posts#show_html', as: :post_html
  # 投稿埋め込み
  get '/@:username/:id/embed', to: 'posts#embed', as: :embed_post

  # 認証
  get '/login', to: 'sessions#new'
  post '/login', to: 'sessions#create'
  delete '/logout', to: 'sessions#destroy', as: :logout

  # 他サーバのページの「フォロー」「ブースト」などから、投稿・アカウントをクライアントで開く
  get '/authorize_interaction', to: 'authorize_interactions#show', as: :authorize_interaction

  # ハッシュタグタイムライン
  get '/tags/:name', to: 'tags#show', as: :tag

  # 検索
  get '/search/index', to: 'search#index', as: :search_index

  # エラーページ
  get '/404', to: 'errors#not_found'
  get '/500', to: 'errors#internal_server_error'

  # 開発環境でのテスト用
  get '/test_500', to: 'errors#test_internal_server_error' if Rails.env.development?
end
