# frozen_string_literal: true

# Mastodon API v1
Rails.application.routes.draw do
  namespace :api do
    namespace :v1 do
      # OAuthとアプリ
      post '/apps', to: 'apps#create'
      get '/apps/verify_credentials', to: 'apps#verify_credentials'

      # アカウント
      get '/accounts', to: 'accounts#index'
      get '/accounts/verify_credentials', to: 'accounts#verify_credentials'
      patch '/accounts/update_credentials', to: 'accounts#update_credentials'
      # プロフィールの編集(Mastodon 4.6の Profile の形)。更新はPATCHでもPUTでも受け付ける(Mastodonと同じ)
      get '/profile', to: 'profiles#show'
      patch '/profile', to: 'profiles#update'
      put '/profile', to: 'profiles#update'
      delete '/profile/avatar', to: 'profiles#destroy_avatar'
      delete '/profile/header', to: 'profiles#destroy_header'
      get '/accounts/relationships', to: 'accounts#relationships'
      get '/accounts/search', to: 'accounts#search'
      get '/accounts/lookup', to: 'accounts#lookup'
      get '/accounts/familiar_followers', to: 'accounts/familiar_followers#index'
      get '/accounts/:id', to: 'accounts#show'
      get '/accounts/:id/statuses', to: 'accounts#statuses'
      get '/accounts/:id/followers', to: 'accounts#followers'
      get '/accounts/:id/following', to: 'accounts#following'
      get '/accounts/:id/featured_tags', to: 'accounts#featured_tags'
      post '/accounts/:id/follow', to: 'accounts#follow'
      post '/accounts/:id/unfollow', to: 'accounts#unfollow'
      post '/accounts/:id/block', to: 'accounts#block'
      post '/accounts/:id/unblock', to: 'accounts#unblock'
      post '/accounts/:id/mute', to: 'accounts#mute'
      post '/accounts/:id/unmute', to: 'accounts#unmute'
      post '/accounts/:id/note', to: 'accounts#note'
      post '/accounts/:id/remove_from_followers', to: 'follower_removals#create'
      get '/accounts/:id/lists', to: 'accounts#lists'

      # ステータス
      post '/statuses/:id/quotes/:quoting_status_id/revoke', to: 'statuses#revoke_quote'
      resources :statuses, only: %i[index show create destroy update] do
        member do
          get :context
          get :history
          get :source
          post :favourite
          post :unfavourite
          post :reblog
          post :unreblog
          post :quote
          get :quoted_by
          get :quotes
          put :interaction_policy
          get :reblogged_by
          get :favourited_by
          post :pin
          post :unpin
          post :bookmark
          post :unbookmark
          post :mute
          post :unmute
        end
      end

      # タグ
      resources :tags, only: [:show] do
        member do
          post :follow
          post :unfollow
        end
      end

      # タイムライン
      get '/timelines/home', to: 'timelines#home'
      get '/timelines/public', to: 'timelines#public'
      get '/timelines/tag/:hashtag', to: 'timelines#tag'
      get '/timelines/list/:id', to: 'timelines#list'

      # インスタンス。知っているドメインの一覧(/instance/peers)は出さない。1人用のサーバでは、所有者が
      # やりとりした相手のサーバの一覧になるため(Mastodonの peers_api_enabled を切ったときと同じく404)
      get '/instance', to: 'instance#show'
      get '/instance/activity', to: 'instance#activity'
      get '/instance/rules', to: 'instance#rules'
      get '/instance/extended_description', to: 'instance#extended_description'
      get '/instance/translation_languages', to: 'instance#translation_languages'

      # ミュート一覧
      get '/mutes', to: 'mutes#index'

      # ブロック一覧
      get '/blocks', to: 'blocks#index'

      # メディア
      resources :media, only: %i[create show update destroy]

      # ダイレクトメッセージ
      resources :conversations, only: %i[index show destroy] do
        member do
          post :read
          post :unread
        end
      end

      # 通知
      get '/notifications/policy', to: 'notifications/policies#show'
      put '/notifications/policy', to: 'notifications/policies#update'
      patch '/notifications/policy', to: 'notifications/policies#update'
      # 絞り込んだ通知のリクエスト(Mastodon 4.3以降)
      namespace :notifications do
        resources :requests, only: %i[index show] do
          collection do
            post :accept, to: 'requests#accept_bulk'
            post :dismiss, to: 'requests#dismiss_bulk'
            get :merged, to: 'requests#merged'
          end
          member do
            post :accept
            post :dismiss
          end
        end
      end
      resources :notifications, only: %i[index show] do
        collection do
          post :clear
          get :unread_count
        end
        member do
          post :dismiss
        end
      end

      # ストリーミングAPI(WebSocket)
      get '/streaming/health', to: ->(_env) { [200, { 'content-type' => 'text/plain' }, ['OK']] }
      get '/streaming', to: Streaming::Endpoint

      # ドメインブロック
      get '/domain_blocks', to: 'domain_blocks#index'
      get '/domain_blocks/preview', to: 'domain_blocks/previews#show'
      post '/domain_blocks', to: 'domain_blocks#create'
      delete '/domain_blocks', to: 'domain_blocks#destroy'

      # カスタム絵文字
      get '/custom_emojis', to: 'custom_emojis#index'

      # ブックマーク
      get '/bookmarks', to: 'bookmarks#index'

      # お気に入り
      get '/favourites', to: 'favourites#index'

      # フォローリクエスト
      get '/follow_requests', to: 'follow_requests#index'
      post '/follow_requests/:id/authorize', to: 'follow_requests#authorize'
      post '/follow_requests/:id/reject', to: 'follow_requests#reject'

      # マーカー
      get '/markers', to: 'markers#index'
      post '/markers', to: 'markers#create'

      # リスト
      get '/lists', to: 'lists#index'
      post '/lists', to: 'lists#create'
      get '/lists/:id', to: 'lists#show'
      put '/lists/:id', to: 'lists#update'
      delete '/lists/:id', to: 'lists#destroy'
      get '/lists/:id/accounts', to: 'lists#accounts'
      post '/lists/:id/accounts', to: 'lists#add_accounts'
      delete '/lists/:id/accounts', to: 'lists#remove_accounts'

      # 注目タグ
      get '/featured_tags', to: 'featured_tags#index'
      post '/featured_tags', to: 'featured_tags#create'
      delete '/featured_tags/:id', to: 'featured_tags#destroy'
      get '/featured_tags/suggestions', to: 'featured_tags#suggestions'

      # フォロー中のタグ
      get '/followed_tags', to: 'followed_tags#index'

      # 投票
      resources :polls, only: [:show] do
        member do
          post :vote, path: 'votes'
        end
      end

      # 予約投稿
      resources :scheduled_statuses, only: %i[index show update destroy]

      # プロフィールでおすすめするアカウント(letterには無い機能。Mastodonと同じ口だけを用意する)
      get '/endorsements', to: 'endorsements#index'
      get '/accounts/:id/endorsements', to: 'endorsements#account_index'
      post '/accounts/:id/pin', to: 'endorsements#create'
      post '/accounts/:id/endorse', to: 'endorsements#create'
      post '/accounts/:id/unpin', to: 'endorsements#destroy'
      post '/accounts/:id/unendorse', to: 'endorsements#destroy'

      # コレクション(Mastodon 4.6)。letterでは作れない。他サーバの人のコレクションのうち、同意して載っているものを返す
      get '/accounts/:account_id/collections', to: 'collections#index'
      get '/accounts/:account_id/in_collections', to: 'in_collections#index'
      resources :collections, only: %i[show create update destroy] do
        resources :items, only: %i[create destroy], controller: 'collection_items' do
          member do
            post :revoke
          end
        end
      end

      # レポート（スタブ）
      post '/reports', to: 'reports#create'

      # サジェスト
      get '/suggestions', to: 'suggestions#index'
      delete '/suggestions/:id', to: 'suggestions#destroy'

      # トレンド
      get '/trends', to: 'trends#index'
      get '/trends/tags', to: 'trends#tags'
      get '/trends/statuses', to: 'trends#statuses'
      get '/trends/links', to: 'trends#links'

      # フィルター
      resources :filters

      # 設定
      get '/preferences', to: 'preferences#show'

      # 年間のまとめ(#Wrapstodon)。letter は作らないので、まとめが無いときの Mastodon と同じ答えだけを返す
      resources :annual_reports, only: %i[index show] do
        member do
          post :read
          post :generate
          get :state
        end
      end

      # お知らせ
      get '/announcements', to: 'announcements#index'
      post '/announcements/:id/dismiss', to: 'announcements#dismiss'
      put '/announcements/:announcement_id/reactions/:id', to: 'announcements/reactions#update'
      delete '/announcements/:announcement_id/reactions/:id', to: 'announcements/reactions#destroy'

      # プッシュ通知登録
      namespace :push do
        get '/subscription', to: 'subscription#show'
        post '/subscription', to: 'subscription#create'
        put '/subscription', to: 'subscription#update'
        delete '/subscription', to: 'subscription#destroy'
      end

      # Admin API
      namespace :admin do
        get '/dashboard', to: 'dashboard#show'

        resources :accounts, only: %i[index show destroy] do
          member do
            post :enable
            post :suspend
          end
        end

        resources :reports, only: %i[index show] do
          member do
            post :assign_to_self
            post :unassign
            post :resolve
            post :reopen
          end
        end
      end
    end
  end
end
