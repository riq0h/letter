# frozen_string_literal: true

require 'rails_helper'
require 'vips'

# libvipsは、扱う形式の読み込み器だけを使う(config/initializers/vips.rb)
RSpec.describe 'libvips loaders' do # rubocop:disable RSpec/DescribeClass
  let(:image) { Vips::Image.black(8, 8).new_from_image([200, 30, 30]).copy(interpretation: :srgb) }

  it 'opens JPEG, PNG and WebP' do
    %w[.jpg .png .webp].each do |format|
      expect(Vips::Image.new_from_buffer(image.write_to_buffer(format), '').width).to eq(8), format
    end
  end

  it 'opens GIF' do
    gif = Base64.decode64('R0lGODlhAQABAIAAAP///wAAACH5BAEAAAAALAAAAAABAAEAAAICRAEAOw==')

    expect(Vips::Image.new_from_buffer(gif, '').width).to eq(1)
  end

  it 'does not open SVG' do
    svg = '<svg xmlns="http://www.w3.org/2000/svg" width="8" height="8"><rect width="8" height="8"/></svg>'

    expect { Vips::Image.new_from_buffer(svg, '').width }.to raise_error(Vips::Error)
  end

  it 'does not open PDF' do
    pdf = "%PDF-1.4\n1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj\n2 0 obj<</Type/Pages/Kids[3 0 R]/Count 1>>endobj\n" \
          "3 0 obj<</Type/Page/Parent 2 0 R/MediaBox[0 0 8 8]>>endobj\ntrailer<</Root 1 0 R>>\n%%EOF"

    expect { Vips::Image.new_from_buffer(pdf, '').width }.to raise_error(Vips::Error)
  end
end
