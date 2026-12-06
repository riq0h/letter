# frozen_string_literal: true

require 'rails_helper'

# 閲覧注意のメディアの覆いに出すぼかしを、blurhashから描き戻す
RSpec.describe BlurhashPreview do
  # 左右(または上下)で2色に塗り分けた画像のblurhash(このアプリと同じgemで計算する)
  def split_image_hash(first, second, vertical: false)
    pixels = Array.new(32) do |y|
      Array.new(32) do |x|
        position = vertical ? y : x
        position < 16 ? first : second
      end
    end
    Blurhash.encode(32, 32, pixels.flatten, x_comp: 4, y_comp: 3)
  end

  let(:red) { [220, 20, 20] }
  let(:blue) { [20, 20, 220] }
  let(:green) { [20, 200, 20] }

  it 'draws the colours back where they were, from the top row' do
    across = described_class.decode(split_image_hash(red, blue))
    down = described_class.decode(split_image_hash(green, blue, vertical: true))

    expect([across.size, across.map(&:size).uniq]).to eq([16, [16]])
    expect(across[8][1][0]).to be > across[8][1][2] + 50
    expect(across[8][14][2]).to be > across[8][14][0] + 50
    expect(down[1][8][1]).to be > down[1][8][2] + 50
    expect(down[14][8][2]).to be > down[14][8][1] + 50
  end

  it 'gives a 16x16 bitmap as a data URI, with the bottom row first' do
    uri = described_class.data_uri(split_image_hash(green, blue, vertical: true))

    expect(uri).to start_with('data:image/bmp;base64,')
    bitmap = uri.delete_prefix('data:image/bmp;base64,').unpack1('m0')
    expect(bitmap[0, 2]).to eq('BM')
    expect(bitmap[2, 4].unpack1('V')).to eq(bitmap.bytesize)
    expect(bitmap[18, 8].unpack('l<2')).to eq([16, 16])
    expect(bitmap[28, 2].unpack1('v')).to eq(24)
    expect(bitmap.bytesize).to eq(54 + (16 * 16 * 3))
    blue_part, green_part, = bitmap[54, 3].unpack('C3')
    expect(blue_part).to be > green_part + 50
    blue_part, green_part, = bitmap[54 + (15 * 16 * 3), 3].unpack('C3')
    expect(green_part).to be > blue_part + 50
  end

  it 'gives nothing for a value it cannot draw' do
    [nil, '', 'LEHV6nWB2yk8', 'LEHV6nWB2yk8pyo0adR*.7kCMdn!', 'LEHV6nWB2yk8pyo0adR*.7kCMdnじ', BlurhashGenerator::PLACEHOLDER].each do |value|
      expect(described_class.data_uri(value)).to be_nil, value.inspect
    end
  end
end
