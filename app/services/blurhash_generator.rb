# frozen_string_literal: true

require 'blurhash'

# 画像からblurhash(読み込み中に表示するぼかし)を計算する。成分数はMastodonと同じ4x4。
# 他サーバから届いたblurhashが使える形かも、ここで確かめる
module BlurhashGenerator
  # 値が無いメディアに入れる単色の代替値
  PLACEHOLDER = 'L0Eyb[0000000000000000000000'
  # blurhashは小さい画像で十分なので、この大きさに縮小してから計算する
  MAX_SIZE = 128
  # blurhashに使われる文字(Base83)だけからなる文字列
  BASE83_FORMAT = /\A[0-9A-Za-z\#$%*+,\-.:;=?@\[\]^_{|}~]+\z/
  # 他サーバから受け取る成分の数の上限(横・縦それぞれ)
  MAX_COMPONENTS = 5

  module_function

  # 他サーバから届いたblurhashとして使えるか(MastodonのActivityPub::Parser::MediaAttachmentParser#supported_blurhash? と
  # 同じ)。Base83の文字だけからなり、長さが先頭の文字の示す成分の数と合い、成分の数が横・縦とも5以下のもの
  def supported?(value)
    return false unless value.is_a?(String) && BASE83_FORMAT.match?(value)

    components = Blurhash.components(value)
    components.present? && components.all? { |count| count <= MAX_COMPONENTS }
  end

  # 画像ファイルから計算する。計算できなければnil
  def from_file(path)
    require 'vips'
    from_vips(Vips::Image.thumbnail(path.to_s, MAX_SIZE, height: MAX_SIZE))
  rescue StandardError => e
    Rails.logger.warn "Failed to generate blurhash from file: #{e.message}"
    nil
  end

  # 画像データから計算する。計算できなければnil
  def from_buffer(data)
    require 'vips'
    from_vips(Vips::Image.thumbnail_buffer(data, MAX_SIZE, height: MAX_SIZE))
  rescue StandardError => e
    Rails.logger.warn "Failed to generate blurhash from buffer: #{e.message}"
    nil
  end

  # libvipsの画像から計算する。失敗時は例外を投げる
  def from_vips(image)
    scale = [MAX_SIZE.to_f / image.width, MAX_SIZE.to_f / image.height].min
    image = image.resize(scale) if scale < 1

    # RGBの3チャンネルにそろえる(アルファチャンネルは除く)
    image = image.colourspace('srgb') unless image.interpretation == :srgb
    image = image.extract_band(0, n: 3) if image.bands > 3

    pixels = image.write_to_memory.unpack('C*')
    Blurhash.encode(image.width, image.height, pixels, x_comp: 4, y_comp: 4)
  end
end
