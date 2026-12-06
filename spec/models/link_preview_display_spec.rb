# frozen_string_literal: true

require 'rails_helper'

# リンクプレビューは、表示のときには保存してあるものを使い、リンク先への取得はジョブで行う
RSpec.describe LinkPreview do
  include ActiveJob::TestHelper
  include ActiveSupport::Testing::TimeHelpers

  let(:url) { 'https://news.example/articles/tea' }
  let(:ogp) { { url: url, title: 'お茶の記事', description: '淹れ方', site_name: 'News' } }

  before { allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new) }

  describe '.for_display' do
    before { allow(OgpFetcher).to receive(:fetch).and_raise('no request expected') }

    it 'returns a fresh preview without queueing anything' do
      preview = described_class.create!(ogp)

      expect { expect(described_class.for_display(url)).to eq(preview) }.not_to have_enqueued_job
    end

    it 'returns an old preview as it is and refreshes it in a job, once' do
      preview = described_class.create!(ogp.merge(created_at: 1.month.ago, updated_at: 1.month.ago))

      expect { expect(described_class.for_display(url)).to eq(preview) }
        .to have_enqueued_job(FetchLinkPreviewJob).with(url).at_priority(10)
      expect { described_class.for_display(url) }.not_to have_enqueued_job
    end

    it 'returns nil for an unknown URL and fetches it in a job' do
      expect { expect(described_class.for_display(url)).to be_nil }
        .to have_enqueued_job(FetchLinkPreviewJob).with(url).at_priority(10)
    end
  end

  describe '.fetch_or_create' do
    it 'does not fetch a preview again within a week of the last fetch, however old the record is' do
      described_class.create!(ogp.merge(created_at: 1.year.ago, updated_at: 1.day.ago))
      allow(OgpFetcher).to receive(:fetch)

      described_class.fetch_or_create(url)

      expect(OgpFetcher).not_to have_received(:fetch)
    end

    it 'counts an old preview as fetched again even when its content has not changed' do
      preview = described_class.create!(ogp.merge(created_at: 1.month.ago, updated_at: 1.month.ago))
      allow(OgpFetcher).to receive(:fetch).and_return(ogp)

      expect(described_class.fetch_or_create(url)).to eq(preview)

      expect(preview.reload).to be_fresh
    end

    it 'keeps the old preview when the page cannot be fetched, and waits before the next try' do
      preview = described_class.create!(ogp.merge(created_at: 1.month.ago, updated_at: 1.month.ago))
      allow(OgpFetcher).to receive(:fetch).and_return(nil)

      described_class.fetch_or_create(url)

      expect(preview.reload).to have_attributes(title: 'お茶の記事')
      expect(preview).to be_fresh
      expect { expect(described_class.for_display(url)).to eq(preview) }.not_to have_enqueued_job
    end

    it 'remembers a URL that cannot be fetched, so that showing the post does not fetch it again' do
      allow(OgpFetcher).to receive(:fetch).and_return(nil)

      described_class.fetch_or_create(url)
      described_class.fetch_or_create(url)

      expect(OgpFetcher).to have_received(:fetch).once
      expect(described_class.find_by(url: url)).to have_attributes(title: nil)
      expect { described_class.for_display(url) }.not_to have_enqueued_job
    end

    it 'tries a URL that could not be fetched again after a day' do
      allow(OgpFetcher).to receive(:fetch).and_return(nil, ogp)
      described_class.fetch_or_create(url)

      travel_to(25.hours.from_now) do
        expect(described_class.fetch_or_create(url)).to have_attributes(title: 'お茶の記事')
      end
    end
  end
end
