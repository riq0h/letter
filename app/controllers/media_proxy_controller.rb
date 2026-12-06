# frozen_string_literal: true

class MediaProxyController < ApplicationController
  # GET /media_proxy/:id
  def show
    media = proxyable_media
    return head :not_found unless media

    if media.file.attached?
      redirect_to media.url, allow_other_host: true
    else
      request_download(media)
      redirect_to media.remote_url, allow_other_host: true
    end
  end

  # GET /media_proxy/:id/small
  # 縮小版は画像として読まれる。サムネイルの無い動画・音声は、ファイルそのものへ転送せずに404を返し、
  # 取り込み(サムネイルも作る)を予約する
  def small
    media = proxyable_media
    return head :not_found unless media

    if media.thumbnail.attached?
      redirect_to media.preview_url, allow_other_host: true
    elsif media.file.attached? && media.image?
      redirect_to media.url, allow_other_host: true
    elsif media.image?
      redirect_to media.remote_url, allow_other_host: true
    else
      request_download(media) unless media.file.attached?
      head :not_found
    end
  end

  private

  # 中継するのは、他サーバの投稿に付いたメディアだけ
  # (Mastodonの MediaAttachment.attached に、他サーバのものという条件を足したもの)。
  # 自サーバのメディアはAPIがストレージのURLを直接返すので、ここを通す必要がない。
  # フォロワー限定・ダイレクトの投稿のメディアは、APIが返す署名付きのIDでだけ引ける。
  # Mastodonは authorize @media_attachment, :download? (MediaAttachmentPolicy。
  # 中で StatusPolicy#show? を見る)で閲覧者を確かめるが、
  # クライアントは画像の取得に認証情報を付けないので、推測できないURLで代える
  def proxyable_media
    media = MediaAttachment.attached
                           .where.not(remote_url: [nil, ''])
                           .joins(:actor).where(actors: { local: false })
                           .for_proxy_param(params[:id])
    # 転送先にするのは http(s) のURLだけ
    media if media&.remote_url.to_s.match?(/\Ahttps?:\/\//i)
  end

  # 同じメディアへのアクセスが続いても、取り込みのジョブは30分に一度だけ積む
  def request_download(media)
    return unless media.supported_format?
    return unless Rails.cache.write("media_download:#{media.id}", true, expires_in: 30.minutes, unless_exist: true)

    RemoteMediaDownloadJob.perform_later(media.id)
  end
end
