# frozen_string_literal: true

# 他サーバの画像を開くとき、libvipsが中身から選ぶ読み込み器を、扱う形式のものだけに絞る(Mastodonと同じ)。
# ImageMagick・poppler・librsvg などの読み込み器は、細工したファイルで攻撃を受けやすい。
# 読み込み: JPEG・PNG・WebP・GIF・HEIF(HEIC・AVIF)、書き出し: JPEG・PNG・WebP
ENV['VIPS_BLOCK_UNTRUSTED'] = 'true'
require 'vips'

Vips.block('VipsForeign', true)
%w[
  VipsForeignLoadNsgif
  VipsForeignLoadJpeg
  VipsForeignLoadPng
  VipsForeignLoadWebp
  VipsForeignLoadHeif
  VipsForeignSavePng
  VipsForeignSaveSpng
  VipsForeignSaveJpeg
  VipsForeignSaveWebp
].each { |operation| Vips.block(operation, false) }
Vips.block_untrusted(true)
