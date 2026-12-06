# frozen_string_literal: true

# メディア・アセット関連ルート
Rails.application.routes.draw do
  # メディアプロキシ（リモートメディアのキャッシュ配信）
  get '/media_proxy/:id', to: 'media_proxy#show', as: :media_proxy
  get '/media_proxy/:id/small', to: 'media_proxy#small', as: :media_proxy_small

  # ヘッダー画像の無いアカウントのヘッダー(APIが返すURL)
  get DefaultHeaderImage::PATH, to: DefaultHeaderImage, format: false
end