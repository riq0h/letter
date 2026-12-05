# frozen_string_literal: true

require 'rails_helper'

# 他サーバの投稿の言語の読み取り(Mastodonの StatusParser#language と同じ)
RSpec.describe ActivityPubLanguage do
  describe '.of' do
    it 'takes the first key of the contentMap' do
      expect(described_class.of('contentMap' => { 'en' => '<p>Hi</p>', 'de' => '<p>Hallo</p>' })).to eq('en')
    end

    it 'falls back to the nameMap, then to the summaryMap' do
      expect(described_class.of('nameMap' => { 'fr' => 'Sondage' }, 'summaryMap' => { 'de' => 'Achtung' })).to eq('fr')
      expect(described_class.of('summaryMap' => { 'de' => 'Achtung' })).to eq('de')
    end

    it 'skips maps that are empty or not a Hash' do
      expect(described_class.of('contentMap' => {}, 'nameMap' => 'en', 'summaryMap' => { 'ko' => '주의' })).to eq('ko')
    end

    it 'is nil when no map names a language' do
      expect(described_class.of('content' => '<p>Hi</p>')).to be_nil
      expect(described_class.of('contentMap' => { '' => '<p>Hi</p>' })).to be_nil
      expect(described_class.of(nil)).to be_nil
    end
  end

  describe '.normalize' do
    it 'writes language codes in lower case and regional Chinese codes as Mastodon does' do
      expect(described_class.normalize('EN')).to eq('en')
      expect(described_class.normalize('zh-tw')).to eq('zh-TW')
      expect(described_class.normalize('ZH-YUE')).to eq('zh-YUE')
    end

    it 'keeps other codes as they are' do
      expect(described_class.normalize('en-US')).to eq('en-US')
      expect(described_class.normalize('pt-br')).to eq('pt-br')
    end
  end

  # クライアントが選んだ言語は、言語のタグに見えるときだけ受け付ける
  describe '.from_client' do
    it 'normalizes a language tag' do
      expect(described_class.from_client(' EN ')).to eq('en')
      expect(described_class.from_client('zh-tw')).to eq('zh-TW')
      expect(described_class.from_client('sr-Latn-RS')).to eq('sr-Latn-RS')
    end

    it 'is nil for anything that does not look like a language tag' do
      ['日本語', 'japanese', 'j', 'en_US', '<b>en</b>', "en-#{'x' * 9}", 'en-a-b-c-d', '', nil].each do |value|
        expect(described_class.from_client(value)).to be_nil, "expected #{value.inspect} to be rejected"
      end
    end
  end
end
