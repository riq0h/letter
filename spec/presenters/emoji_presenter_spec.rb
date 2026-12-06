# frozen_string_literal: true

require 'rails_helper'

RSpec.describe EmojiPresenter do
  describe '#extract_shortcodes' do
    it 'extracts unique shortcodes from text' do
      text = 'Hello :smile: and :heart: and :smile: again!'
      presenter = described_class.new(text)

      result = presenter.extract_shortcodes

      expect(result).to contain_exactly('smile', 'heart')
    end

    it 'extracts one-character shortcodes' do
      expect(described_class.new('Misskey :a: emoji').extract_shortcodes).to eq(['a'])
    end

    it 'returns empty array for text without shortcodes' do
      text = 'Hello world!'
      presenter = described_class.new(text)

      result = presenter.extract_shortcodes

      expect(result).to be_empty
    end
  end

  describe '#to_html with mocked emoji' do
    let(:mock_emoji) do
      instance_double(CustomEmoji,
                      shortcode: 'smile',
                      image_url: 'https://example.com/emoji/smile.png')
    end

    before do
      allow_any_instance_of(described_class).to receive(:find_emoji)
        .with('smile').and_return(mock_emoji)
      allow_any_instance_of(described_class).to receive(:find_emoji)
        .with('unknown').and_return(nil)
    end

    it 'converts emoji shortcodes to HTML' do
      text = 'Hello :smile: world!'
      presenter = described_class.new(text)

      result = presenter.to_html

      expect(result).to include('<img')
      expect(result).to include('custom-emoji')
      expect(result).to include(':smile:')
      expect(result).to include('https://example.com/emoji/smile.png')
    end

    it 'preserves text without emoji shortcodes' do
      text = 'Hello world!'
      presenter = described_class.new(text)

      result = presenter.to_html

      expect(result).to eq('Hello world!')
    end

    it 'handles unknown emoji shortcodes' do
      text = 'Hello :unknown: world!'
      presenter = described_class.new(text)

      result = presenter.to_html

      expect(result).to eq('Hello :unknown: world!')
    end
  end

  describe '#used_emojis with mocked data' do
    let(:mock_emoji) do
      instance_double(CustomEmoji, shortcode: 'smile')
    end

    before do
      local_scope = instance_double(ActiveRecord::Relation)
      remote_scope = instance_double(ActiveRecord::Relation)

      allow(local_scope).to receive(:where).and_return([mock_emoji])
      allow(CustomEmoji).to receive_messages(enabled: CustomEmoji, visible: local_scope, remote: remote_scope)
      allow(remote_scope).to receive(:where).and_return([])
    end

    it 'returns emoji objects for shortcodes in text' do
      text = 'Hello :smile: world!'
      presenter = described_class.new(text)

      result = presenter.used_emojis

      expect(result).to include(mock_emoji)
    end
  end

  describe '.present_with_emojis' do
    before do
      allow_any_instance_of(described_class).to receive(:to_html)
        .and_return('Hello <img>emoji</img> world!')
    end

    it 'converts emojis to HTML using class method' do
      text = 'Hello :smile: world!'

      result = described_class.present_with_emojis(text)

      expect(result).to eq('Hello <img>emoji</img> world!')
    end
  end

  describe '.extract_emojis_from' do
    before do
      allow_any_instance_of(described_class).to receive(:used_emojis)
        .and_return(['mock_emoji'])
    end

    it 'extracts emoji objects using class method' do
      text = 'Hello :smile: world!'

      result = described_class.extract_emojis_from(text)

      expect(result).to eq(['mock_emoji'])
    end
  end

  describe '.extract_shortcodes_from' do
    it 'extracts shortcodes using class method' do
      text = 'Hello :smile: and :heart: world!'

      result = described_class.extract_shortcodes_from(text)

      expect(result).to contain_exactly('smile', 'heart')
    end
  end

  describe 'HTML generation' do
    let(:mock_emoji) do
      instance_double(CustomEmoji,
                      shortcode: 'smile',
                      image_url: 'https://example.com/emoji/smile.png')
    end

    before do
      allow_any_instance_of(described_class).to receive(:find_emoji)
        .and_return(mock_emoji)
    end

    it 'generates proper HTML attributes' do
      text = 'Hello :smile: world!'
      presenter = described_class.new(text)

      result = presenter.to_html

      expect(result).to include('class="custom-emoji"')
      expect(result).to include('alt=":smile:"')
      expect(result).to include('title=":smile:"')
      expect(result).to include('draggable="false"')
      expect(result).to include('style=')
    end

    it 'includes proper CSS styling' do
      text = 'Hello :smile: world!'
      presenter = described_class.new(text)

      result = presenter.to_html

      expect(result).to include('width: 1.2em')
      expect(result).to include('height: 1.2em')
      expect(result).to include('display: inline-block')
      expect(result).to include('vertical-align: text-bottom')
      expect(result).to include('object-fit: contain')
    end
  end

  describe 'hyphenated shortcodes' do
    it 'extracts shortcodes with hyphens' do
      text = 'Hello :blob-cat: and :neko-wave:!'
      presenter = described_class.new(text)

      result = presenter.extract_shortcodes

      expect(result).to contain_exactly('blob-cat', 'neko-wave')
    end
  end

  describe 'extract shortcodes from img tags' do
    it 'extracts shortcodes from pre-rendered emoji img tags' do
      text = '<p>Hello <img src="https://example.com/emoji.png" alt=":blobcat:" class="custom-emoji" /> world</p>'
      presenter = described_class.new(text)

      result = presenter.extract_shortcodes

      expect(result).to include('blobcat')
    end

    it 'extracts both plain shortcodes and img alt shortcodes' do
      text = ':smile: and <img src="https://example.com/heart.png" alt=":heart:" class="custom-emoji" />'
      presenter = described_class.new(text)

      result = presenter.extract_shortcodes

      expect(result).to contain_exactly('smile', 'heart')
    end

    it 'deduplicates shortcodes from both sources' do
      text = ':blobcat: <img src="https://example.com/blobcat.png" alt=":blobcat:" class="custom-emoji" />'
      presenter = described_class.new(text)

      result = presenter.extract_shortcodes

      expect(result).to eq(['blobcat'])
    end
  end

  describe 'domain-aware lookup' do
    it 'accepts domain parameter' do
      presenter = described_class.new(':smile:', domain: 'mastodon.example')

      expect(presenter.instance_variable_get(:@domain)).to eq('mastodon.example')
    end

    it 'passes domain via class method' do
      expect(described_class).to receive(:new).with(':smile:', domain: 'example.com').and_call_original

      described_class.extract_emojis_from(':smile:', domain: 'example.com')
    end
  end

  describe 'empty or blank text' do
    it 'handles empty string' do
      presenter = described_class.new('')

      result = presenter.to_html

      expect(result).to eq('')
    end

    it 'handles nil text' do
      presenter = described_class.new(nil)

      result = presenter.to_html

      expect(result).to eq('')
    end
  end

  describe 'escaping' do
    let(:image_url) { 'https://cdn.remote.example/blobcat.png?size=1&v=2' }
    let(:emoji) { instance_double(CustomEmoji, shortcode: 'blobcat', image_url: image_url) }

    before do
      allow_any_instance_of(described_class).to receive(:find_emoji) { |_presenter, code| code == 'blobcat' ? emoji : nil }
    end

    def parse(html)
      Nokogiri::HTML5.fragment(html)
    end

    it 'builds the image with only its own attributes, in plain text and in HTML' do
      ['hi :blobcat:', '<p>hi :blobcat:</p>'].each do |text|
        img = parse(described_class.new(text).to_html).css('img').sole

        expect(img['src']).to eq(image_url)
        expect(img.attributes.keys).to contain_exactly('src', 'alt', 'title', 'class', 'style', 'draggable', 'referrerpolicy')
      end
    end

    it 'renders an image URL with a space in the file name' do
      allow(emoji).to receive(:image_url).and_return('https://cdn.remote.example/blob cat.png')

      img = parse(described_class.new('<p>hi :blobcat:</p>').to_html).css('img').sole

      expect(img['src']).to eq('https://cdn.remote.example/blob cat.png')
    end

    it 'does not render an image URL that would close the attribute' do
      allow(emoji).to receive(:image_url).and_return('https://cdn.remote.example/e.png" onerror="alert(1)')

      expect(described_class.new('hi :blobcat:').to_html).to eq('hi :blobcat:')
      expect(described_class.new('<p>hi :blobcat:</p>').to_html).to eq('<p>hi :blobcat:</p>')
    end

    it 'does not replace shortcodes inside attribute values' do
      fragment = parse(described_class.new('<p><span title=":blobcat:">x</span> :blobcat:</p>').to_html)

      expect(fragment.at_css('span')['title']).to eq(':blobcat:')
      expect(fragment.css('img').size).to eq(1)
      expect(fragment.css('[onerror]')).to be_empty
    end

    it 'leaves the shortcode as text when the image URL is not http(s)' do
      allow(emoji).to receive(:image_url).and_return('javascript:alert(1)')

      expect(described_class.new('<p>:blobcat:</p>').to_html).to eq('<p>:blobcat:</p>')
      expect(described_class.new(':blobcat:').to_html).to eq(':blobcat:')
    end

    it 'leaves the shortcode as text when the stored URL has characters a URL never contains' do
      allow(emoji).to receive(:image_url).and_return('https://a.example/x.png?>https://b.example/onerror=alert(1)//')

      expect(described_class.new('x :blobcat:').to_html).to eq('x :blobcat:')
    end

    it 'does not replace shortcodes in the hidden part of a shortened link' do
      html = described_class.new('<p><span class="invisible">:blobcat:</span> :blobcat:</p>').to_html

      expect(parse(html).css('img').size).to eq(1)
      expect(parse(html).at_css('span.invisible').text).to eq(':blobcat:')
    end

    it 'keeps the rest of the HTML when replacing' do
      html = described_class.new('<p>a &amp; b :blobcat: <a href="https://remote.example/:blobcat:/">link</a></p>').to_html
      fragment = parse(html)

      expect(fragment.at_css('a')['href']).to eq('https://remote.example/:blobcat:/')
      expect(fragment.text).to include('a & b')
      expect(fragment.css('img').size).to eq(1)
    end
  end
end
