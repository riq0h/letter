# frozen_string_literal: true

require 'rails_helper'

# 表示に使ったリンクプレビューは、使った時刻を取得の時刻とは別に記録する。
# 保持期間の掃除では消えず、取り直しの時期は変わらない
RSpec.describe LinkPreview do
  describe '.mark_used' do
    it 'records the use without making an old preview look freshly fetched' do
      preview = described_class.create!(url: 'https://news.example/a', title: 'A', updated_at: 30.days.ago)

      described_class.mark_used([preview, nil])

      preview.reload
      expect(preview.last_used_at).to be_within(1.minute).of(Time.current)
      expect(preview.updated_at).to be_within(1.minute).of(30.days.ago)
      expect(preview).not_to be_fresh
    end

    it 'does not write for a preview that was fetched recently' do
      preview = described_class.create!(url: 'https://news.example/b', title: 'B', updated_at: 2.days.ago)

      described_class.mark_used(preview)

      expect(preview.reload.last_used_at).to be_nil
    end

    it 'does not write again for a preview that was marked recently' do
      preview = described_class.create!(url: 'https://news.example/d', title: 'D', updated_at: 30.days.ago,
                                        last_used_at: 2.days.ago)

      expect { described_class.mark_used(preview) }.not_to(change { preview.reload.last_used_at })
    end
  end

  describe 'a status shown through the API' do
    include ActiveJob::TestHelper

    let(:serializer) do
      Class.new do
        include StatusSerializationHelper

        public :preload_link_previews
      end.new
    end
    let(:owner) { create(:actor, local: true) }
    let(:status) { create(:activity_pub_object, actor: owner, content: '<p><a href="https://news.example/c">https://news.example/c</a></p>') }
    let!(:preview) { described_class.create!(url: 'https://news.example/c', title: 'C', updated_at: 30.days.ago) }

    before do
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
      clear_enqueued_jobs
    end

    it 'marks the preview of the card as used' do
      serializer.preload_link_previews([status])

      expect(preview.reload.last_used_at).to be_within(1.minute).of(Time.current)
    end

    it 'still fetches the old preview again when the page is shown on the web' do
      serializer.preload_link_previews([status])

      described_class.for_display(preview.url)

      expect(FetchLinkPreviewJob).to have_been_enqueued.with(preview.url)
    end

    it 'still fetches the old preview again when another status with the link arrives' do
      serializer.preload_link_previews([status])
      allow(OgpFetcher).to receive(:fetch).and_return({ url: preview.url, title: 'C, revised' })

      FetchLinkPreviewJob.perform_now(preview.url)

      expect(preview.reload.title).to eq('C, revised')
    end
  end
end
