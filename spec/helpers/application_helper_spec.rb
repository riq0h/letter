# frozen_string_literal: true

require 'rails_helper'

RSpec.describe ApplicationHelper, type: :helper do
  describe '#background_color' do
    before do
      # テスト用のInstanceConfig設定をクリア
      InstanceConfig.delete_all
      Rails.cache.clear
    end

    context 'when background_color is configured in database' do
      it 'returns the configured background color' do
        InstanceConfig.set('background_color', '#ff0000')

        expect(helper.background_color).to eq('#ff0000')
      end
    end

    context 'when background_color is not configured' do
      it 'returns the default color' do
        expect(helper.background_color).to eq('#fdfbfb')
      end
    end
  end

  describe 'StatusSerializer inclusion' do
    it 'includes StatusSerializer module' do
      expect(helper.class.ancestors).to include(StatusSerializer)
    end
  end
end
