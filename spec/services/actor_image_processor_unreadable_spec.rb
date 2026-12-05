# frozen_string_literal: true

require 'rails_helper'

# libvipsで読めないアバターは、ラスタ画像の形式のときだけ元のまま使う
RSpec.describe ActorImageProcessor do
  let(:processor) { described_class.new(create(:actor, :remote)) }

  def process(bytes, content_type)
    processor.send(:process_avatar_image, StringIO.new(bytes), fallback_filename: 'avatar', fallback_content_type: content_type)
  end

  it 'does not keep an SVG avatar' do
    svg = '<svg xmlns="http://www.w3.org/2000/svg" width="8" height="8"><rect width="8" height="8"/></svg>'

    expect(process(svg, 'image/svg+xml')).to be_nil
  end

  it 'keeps an unreadable file that claims a raster image type as it is' do
    result = process('not really a jpeg', 'image/jpeg')

    expect(result[:content_type]).to eq('image/jpeg')
  end
end
