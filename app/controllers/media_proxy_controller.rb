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
  def small
    media = proxyable_media
    return head :not_found unless media

    if media.thumbnail.attached?
      redirect_to media.preview_url, allow_other_host: true
    elsif media.file.attached? && media.image?
      redirect_to media.url, allow_other_host: true
    else
      redirect_to media.remote_url, allow_other_host: true
    end
  end

  private

  # 中継するのは、他サーバの投稿に付いたメディアだけ(Mastodonの MediaAttachment.remote.attached と同じ)。
  # 自サーバのメディアはAPIがストレージのURLを直接返すので、ここを通す必要がない
  def proxyable_media
    media = MediaAttachment.attached
                           .where.not(remote_url: [nil, ''])
                           .joins(:actor).where(actors: { local: false })
                           .find_by(id: params[:id])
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
