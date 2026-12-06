# frozen_string_literal: true

# Mastodon API v2
Rails.application.routes.draw do
  namespace :api do
    namespace :v2 do
      # 検索機能
      get '/search', to: 'search#index'

      # インスタンス (v2)
      get '/instance', to: 'instance#show'

      # サジェスト (v2)
      get '/suggestions', to: 'suggestions#index'

      # トレンド (v2)
      get '/trends/tags', to: 'trends#tags'
      get '/trends/statuses', to: 'trends#statuses'
      get '/trends/links', to: 'trends#links'

      # 通知 (v2) - グループ化通知
      get '/notifications', to: 'notifications#index'
      get '/notifications/unread_count', to: 'notifications#unread_count'
      post '/notifications/clear', to: 'notifications#clear'
      get '/notifications/policy', to: 'notifications/policies#show'
      put '/notifications/policy', to: 'notifications/policies#update'
      patch '/notifications/policy', to: 'notifications/policies#update'
      get '/notifications/:group_key', to: 'notifications#show'
      get '/notifications/:group_key/accounts', to: 'notifications#accounts'
      post '/notifications/:group_key/dismiss', to: 'notifications#dismiss'

      # フィルター (v2)。キーワードと隠す投稿は、1つずつも扱える(Mastodonと同じ)
      resources :filters do
        scope module: :filters do
          resources :keywords, only: %i[index create]
          resources :statuses, only: %i[index create]
        end
      end
      namespace :filters do
        resources :keywords, only: %i[show update destroy]
        resources :statuses, only: %i[show destroy]
      end

      # メディア (v2)
      resources :media, only: [:create]
    end
  end
end
