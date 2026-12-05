# frozen_string_literal: true

require 'rails_helper'

RSpec.describe HashtagExtractor do
  describe '.extract_hashtags' do
    def extract(text)
      described_class.extract_hashtags(text)
    end

    it 'takes a hashtag only at the start of the text or after a space' do
      expect(extract("#ruby It's #rails\n#sqlite\u3000#全角スペースの後")).to eq(%w[ruby rails sqlite 全角スペースの後])
    end

    it 'ignores a # inside a word, a URL or an HTML entity' do
      expect(extract('https://example.com/page#section issue#12 C#で書いた It&#39;s')).to be_empty
    end

    it 'requires a letter in the name' do
      expect(extract('#123 #123abc #abc123')).to eq(%w[123abc abc123])
    end

    it 'ends the name at Japanese punctuation and at the full-width space' do
      expect(extract("#ラーメン。うまい #タグ\u3000本文 #Ruby、明日")).to eq(%w[ラーメン タグ Ruby])
    end

    it 'accepts the full-width number sign' do
      expect(extract('＃全角')).to eq(['全角'])
    end

    it 'keeps a hyphen inside the name but not at its ends' do
      expect(extract('#foo-bar #foo- #-baz')).to eq(%w[foo-bar foo])
    end

    it 'does not take the scheme of a URL that follows without a space' do
      expect(extract('#rubyhttps://example.com/')).to eq(['ruby'])
    end
  end

  describe '.extract_hashtags_with_indices' do
    it 'returns the position of the sign and the end of the name' do
      text = "本文\u3000＃タグ\u3000次"

      expect(described_class.extract_hashtags_with_indices(text)).to eq([{ hashtag: 'タグ', indices: [3, 6] }])
    end
  end

  describe '.extract_hashtags_from_html' do
    def extract(html)
      described_class.extract_hashtags_from_html(html)
    end

    it 'treats paragraph and line breaks as spaces' do
      html = '<p>line</p><p>#ruby</p><p>#rails<br>next</p><p>#sqlite</p><p>after</p>'

      expect(extract(html)).to eq(%w[ruby rails sqlite])
    end

    it 'reads the hashtags that Mastodon has linked' do
      html = '<p>Hello <a href="https://mastodon.example/tags/ruby" class="mention hashtag" rel="tag">#<span>ruby</span></a></p>'

      expect(extract(html)).to eq(['ruby'])
    end

    it 'reads a hashtag link right after a word, and ends the name with the link' do
      html = '<p>日本語<a href="https://misskey.example/tags/タグ">#タグ</a>-tail</p>'

      expect(extract(html)).to eq(['タグ'])
    end

    it 'does not take the fragment of a link that Mastodon has split for display' do
      html = '<p><a href="https://example.com/a-long-path/page#section" rel="nofollow noopener" target="_blank">' \
             '<span class="invisible">https://</span><span class="ellipsis">example.com/a-long-path/page</span>' \
             '<span class="invisible">#section</span></a></p>'

      expect(extract(html)).to be_empty
    end

    it 'does not look into attribute values' do
      expect(extract('<p><img alt=" #notatag" src="https://example.com/a.png"> text</p>')).to be_empty
    end

    it 'does not read elements that are not displayed' do
      expect(extract('<p>a</p><style>#notatag { color: red }</style><p>#ok</p>')).to eq(['ok'])
    end
  end
end
