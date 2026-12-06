# frozen_string_literal: true

require 'blurhash'

# blurhashを、ぼかした小さな画像(BMPのdata URI)に描き戻す。閲覧注意のメディアの覆いに使い、
# 元の画像を読み込まずに色合いだけを見せる(MastodonのWeb画面が、隠したメディアの代わりにblurhashを描くのと同じ)。
# 描き方は blurhash の参照実装(woltapp/blurhash の decode)と同じ
module BlurhashPreview
  # 描き戻す画像の幅と高さ(画素)。表示するときは、CSSで覆い全体に引き伸ばす
  SIZE = 16
  DIGITS = Blurhash::Base83::DIGIT_CHARACTERS

  module_function

  # 読めない値と、単色の代替値(BlurhashGenerator::PLACEHOLDER)ならnil
  def data_uri(blurhash)
    rows = decode(blurhash.to_s)
    return if rows.nil?

    "data:image/bmp;base64,#{[bitmap(rows)].pack('m0')}"
  end

  # SIZE×SIZEの画素を、上の行から順に、[r, g, b](0〜255)の配列の配列で返す。読めない値ならnil
  def decode(blurhash)
    return if blurhash.length < 6 || blurhash == BlurhashGenerator::PLACEHOLDER
    return unless blurhash.each_char.all? { |char| DIGITS.include?(char) }

    x_comp, y_comp = Blurhash.components(blurhash)
    return if x_comp.nil?

    colors = component_colors(blurhash, x_comp * y_comp).each_slice(x_comp).to_a
    cos_x = Array.new(x_comp) { |i| Array.new(SIZE) { |x| Math.cos(Math::PI * x * i / SIZE) } }
    cos_y = Array.new(y_comp) { |j| Array.new(SIZE) { |y| Math.cos(Math::PI * y * j / SIZE) } }

    # 画素の色は、成分の色に横と縦の余弦を掛けた和。横方向の和を列(x)ごとに先に求めておき、
    # 各画素では縦方向の和だけを取る
    by_column = Array.new(SIZE) do |x|
      weights = cos_x.map { |cos| cos[x] }
      colors.map { |row_colors| weighted_sum(row_colors, weights) }
    end
    Array.new(SIZE) do |y|
      weights = cos_y.map { |cos| cos[y] }
      Array.new(SIZE) { |x| weighted_sum(by_column[x], weights).map { |value| linear_to_srgb(value) } }
    end
  end

  # 色([r, g, b])の重み付きの和
  def weighted_sum(colors, weights)
    r = g = b = 0.0
    colors.each_with_index do |(color_r, color_g, color_b), index|
      r += color_r * weights[index]
      g += color_g * weights[index]
      b += color_b * weights[index]
    end
    [r, g, b]
  end

  # 成分ごとの色(線形の値)。先頭は平均の色(DC)、残りは揺らぎの成分(AC)
  def component_colors(blurhash, count)
    max_ac = (Blurhash::Base83.decode83(blurhash[1]) + 1) / 166.0

    Array.new(count) do |index|
      if index.zero?
        value = Blurhash::Base83.decode83(blurhash[2, 4])
        [value >> 16, (value >> 8) & 255, value & 255].map { |channel| srgb_to_linear(channel) }
      else
        value = Blurhash::Base83.decode83(blurhash[4 + (index * 2), 2])
        [value / (19 * 19), (value / 19) % 19, value % 19].map do |quantized|
          normalized = (quantized - 9) / 9.0
          normalized * normalized.abs * max_ac
        end
      end
    end
  end

  def srgb_to_linear(channel)
    value = channel / 255.0
    value <= 0.04045 ? value / 12.92 : ((value + 0.055) / 1.055)**2.4
  end

  def linear_to_srgb(value)
    value = value.clamp(0.0, 1.0)
    srgb = value <= 0.0031308 ? value * 12.92 : (1.055 * (value**(1 / 2.4))) - 0.055
    (srgb * 255).round
  end

  # 24ビットのBMP。画素は下の行から、B・G・Rの順に書き、各行を4バイトの倍数にそろえる
  def bitmap(rows)
    width = rows.first.size
    padding = "\0".b * (-width * 3 % 4)
    pixels = rows.reverse.map { |row| row.flat_map { |r, g, b| [b, g, r] }.pack('C*') + padding }.join
    header = ['BM', 54 + pixels.bytesize, 0, 54, 40, width, rows.size, 1, 24, 0, pixels.bytesize, 2835, 2835, 0, 0]
    header.pack('a2V3Vl<2v2V2l<2V2') + pixels
  end
end
