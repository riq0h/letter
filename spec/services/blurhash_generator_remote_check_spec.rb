# frozen_string_literal: true

require 'rails_helper'

# 他サーバから届いたblurhashは、Mastodon(MediaAttachmentParser#supported_blurhash?)と同じ規則で、
# 使える形のものだけを受け取る
RSpec.describe BlurhashGenerator do
  describe '.supported?' do
    it 'accepts a blurhash in the right form, including the placeholder' do
      expect(described_class.supported?('LEHV6nWB2yk8pyo0adR*.7kCMdnj')).to be true
      expect(described_class.supported?(described_class::PLACEHOLDER)).to be true
    end

    it 'rejects a value that is not a string or is empty' do
      expect(described_class.supported?(nil)).to be false
      expect(described_class.supported?('')).to be false
      expect(described_class.supported?({ 'x' => 1 })).to be false
      expect(described_class.supported?(%w[LEHV6nWB2yk8pyo0adR*.7kCMdnj])).to be false
    end

    it 'rejects characters outside Base83, including a line break' do
      expect(described_class.supported?('LEHV6nWB2yk8pyo0adR*.7kCMdn ')).to be false
      expect(described_class.supported?("LEHV6nWB2yk8pyo0adR*.7kCMd\nj")).to be false
    end

    it 'rejects a length that does not match the number of components' do
      expect(described_class.supported?('LEHV6nWB2yk8pyo0adR*.7kCMdn')).to be false
      expect(described_class.supported?("LEHV6nWB2yk8pyo0adR*.7kCMdnj#{'0' * 2000}")).to be false
    end

    it 'rejects more than 5 components on either side' do
      # 先頭の文字 o は横6・縦6の成分(長さ 4 + 2 * 6 * 6)
      expect(described_class.supported?("o#{'0' * 75}")).to be false
    end
  end
end
