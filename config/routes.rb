# frozen_string_literal: true

Rails.application.routes.draw do
  # QuoteAuthorization endpoint for FEP-044f
  get '/quote_auth/:id', to: 'activity_pub/quote_authorizations#show', as: :quote_authorization
  # コレクションに載ることへの同意の証明(FEP-7aa9のFeatureAuthorization)
  get '/feature_auth/:id', to: 'activity_pub/feature_authorizations#show', as: :feature_authorization
  # プッシュ通知の送信先から購読を解除する口(送信時のUnsubscribe-URL)
  delete '/api/web/push_subscriptions/:id', to: 'api/web/push_subscriptions#destroy', as: :web_push_unsubscribe
  # ヘルスチェックエンドポイント
  get 'up' => 'rails/health#show', :as => :rails_health_check

  # ================================
  # 分割されたルートファイルを読み込み
  # ================================

  # ActivityPub連合関連ルート
  draw :activitypub

  # フロントエンド表示関連ルート
  draw :frontend

  # 管理・設定関連ルート
  draw :admin

  # Mastodon API v1
  draw :api_v1

  # Mastodon API v2
  draw :api_v2

  # メディア・アセット関連ルート
  draw :media

  # ================================
  # その他のシステム統合
  # ================================

  # OAuth 2.0 Routes
  use_doorkeeper do
    controllers tokens: 'oauth/tokens', authorized_applications: 'oauth/authorized_applications'
    # アプリの管理画面(/oauth/applications)は使わない
    skip_controllers :applications
  end

  # ================================
  # キャッチオールルート（最後に配置）
  # ================================

  # 404エラー用のキャッチオールルート。Active Storageは、ファイルの配信(GET/HEAD)だけを通す。
  # 直接アップロード(POST direct_uploads)とディスクへの書き込み(PUT disk)はアプリが使っておらず、
  # 開けておくと誰でも公開ストレージにファイルを置けるので、ここで404にする
  match '*path', to: 'errors#not_found', via: :all, constraints: lambda { |req|
    !(req.path.start_with?('/rails/active_storage') && (req.get? || req.head?))
  }
end
