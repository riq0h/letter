# frozen_string_literal: true

# ヘッダー画像の無いアカウントに返すヘッダー画像(1×1の透明なPNG)。
# MastodonのAPIと同じく /headers/original/missing.png の絶対URLで返す。クライアントには、このURLで
# 「ヘッダー無し」と見分けて自分の背景を出すものがあり、見分けないものも透明な画像を読むだけで済む。
# 相対URLを返すと、クライアントは自分のオリジンで読もうとして、壊れた画像になる
module DefaultHeaderImage
  PATH = '/headers/original/missing.png'
  PNG = Base64.decode64('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVR42mNgAAIAAAUAAen63NgAAAAASUVORK5CYII=').freeze

  module_function

  def url
    "#{Rails.application.config.activitypub.base_url}#{PATH}"
  end

  # ルーティングから呼ぶRackのエンドポイント
  def call(_env)
    [200, { 'content-type' => 'image/png', 'cache-control' => "public, max-age=#{1.year.to_i}" }, [PNG]]
  end
end
