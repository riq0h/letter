# frozen_string_literal: true

require 'rails_helper'

# 表示に使ったリンクプレビューは updated_at を進め、保持期間の掃除で消えないようにする
RSpec.describe LinkPreview do
  describe '.mark_used' do
    it 'moves the timestamp of a preview that was not marked for a while' do
      preview = described_class.create!(url: 'https://news.example/a', title: 'A', updated_at: 30.days.ago)

      described_class.mark_used([preview, nil])

      expect(preview.reload.updated_at).to be_within(1.minute).of(Time.current)
    end

    it 'does not write for a preview that was marked recently' do
      preview = described_class.create!(url: 'https://news.example/b', title: 'B', updated_at: 2.days.ago)

      expect { described_class.mark_used(preview) }.not_to(change { preview.reload.updated_at })
    end
  end

  describe 'a status shown through the API' do
    let(:serializer) do
      Class.new do
        include StatusSerializationHelper

        public :preload_link_previews
      end.new
    end
    let(:owner) { create(:actor, local: true) }
    let(:status) { create(:activity_pub_object, actor: owner, content: '<p><a href="https://news.example/c">https://news.example/c</a></p>') }
    let!(:preview) { described_class.create!(url: 'https://news.example/c', title: 'C', updated_at: 30.days.ago) }

    it 'marks the preview of the card as used' do
      serializer.preload_link_previews([status])

      expect(preview.reload.updated_at).to be_within(1.minute).of(Time.current)
    end
  end
end
