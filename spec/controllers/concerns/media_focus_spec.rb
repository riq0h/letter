# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'MediaAttachment meta.focus' do
  let(:controller_class) do
    Class.new(Api::BaseController) do
      include MediaSerializer
    end
  end

  let(:controller_instance) { controller_class.new }

  describe 'build_media_meta' do
    it 'includes focus when metadata has focus coordinates' do
      media = create(:media_attachment, metadata: { focus_x: 0.5, focus_y: -0.3 }.to_json)

      result = controller_instance.send(:build_media_meta, media)
      expect(result).to have_key(:focus)
      expect(result[:focus][:x]).to eq(0.5)
      expect(result[:focus][:y]).to eq(-0.3)
    end

    it 'does not include focus when metadata has no focus coordinates' do
      media = create(:media_attachment, metadata: { width: 640, height: 480 }.to_json)

      result = controller_instance.send(:build_media_meta, media)
      expect(result).not_to have_key(:focus)
    end

    it 'does not include focus when metadata is nil' do
      media = create(:media_attachment, metadata: nil)

      result = controller_instance.send(:build_media_meta, media)
      expect(result).not_to have_key(:focus)
    end

    # 寸法の分からない添付(解析できなかった動画など)には、幅0・高さ0の寸法を出さない
    it 'omits the size when the width and height are not known' do
      [[0, 0], [nil, nil], [640, 0]].each do |width, height|
        media = create(:media_attachment, :video, width: width, height: height, metadata: nil)

        expect(controller_instance.send(:build_media_meta, media)).to be_nil
      end
    end

    it 'handles focusX/focusY key format' do
      media = create(:media_attachment, metadata: { focusX: 0.0, focusY: 1.0 }.to_json)

      result = controller_instance.send(:build_media_meta, media)
      expect(result).to have_key(:focus)
      expect(result[:focus][:x]).to eq(0.0)
      expect(result[:focus][:y]).to eq(1.0)
    end
  end
end
