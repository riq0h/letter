# frozen_string_literal: true

# テスト環境のキャッシュは何も覚えない(:null_store)。キャッシュで重複や間隔を抑える動きを確かめるspecは、
# `:memory_cache` を付けると、その例の間だけ Rails.cache が覚えるようになる(例ごとに空から始まる)。
# 覚えている中身は memory_cache で読める
RSpec.shared_context 'with memory cache' do
  let(:memory_cache) { ActiveSupport::Cache::MemoryStore.new }

  before { allow(Rails).to receive(:cache).and_return(memory_cache) }
end

RSpec.configure do |config|
  config.include_context 'with memory cache', :memory_cache
end
