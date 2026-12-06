# frozen_string_literal: true

require 'rails_helper'

RSpec.describe InstanceConfig do
  describe '.retention_period' do
    it 'is off for every retention setting by default' do
      periods = described_class::RETENTION_MINIMUM_DAYS.keys.map { |key| described_class.retention_period(key) }

      expect(periods).to all(be_nil)
    end

    it 'returns the configured number of days' do
      described_class.set('content_cache_retention_days', '180')

      expect(described_class.retention_period('content_cache_retention_days')).to eq(180.days)
    end

    it 'stays off for zero, negative and non-numeric values' do
      %w[0 -5 abc 12abc].each do |value|
        described_class.set('tag_history_retention_days', value)

        expect(described_class.retention_period('tag_history_retention_days')).to be_nil
      end
    end

    it 'raises a value below the minimum to the minimum' do
      described_class.set('content_cache_retention_days', '1')
      described_class.set('link_preview_retention_days', '3')

      expect(described_class.retention_period('content_cache_retention_days')).to eq(14.days)
      expect(described_class.retention_period('link_preview_retention_days')).to eq(14.days)
    end
  end
end
