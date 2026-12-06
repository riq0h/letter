# frozen_string_literal: true

# Webのページで動画・音声を表示するためのヘルパ
module MediaPlayerHelper
  # <video> に付ける poster 属性。サムネイルがあるときだけ付ける。動画は preload="none" にして、再生するまで
  # 読み込ませず、サムネイルを見せる(Mastodonの動画の表示と同じ)
  def video_poster_attribute(media)
    poster = media.preview_url
    poster.present? ? tag.attributes(poster: poster) : ''
  end
end
