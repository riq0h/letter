# frozen_string_literal: true

require 'rails_helper'

RSpec.describe RemoteObjectConversion do
  describe '.acceptable?' do
    it 'accepts posts and the types shown as a link' do
      accepted = %w[Note Question Article Page Video Audio Image Event].select { |type| described_class.acceptable?(type) }

      expect(accepted.size).to eq(8)
    end

    it 'does not accept other types' do
      expect(described_class.acceptable?('ChatMessage')).to be false
      expect(described_class.acceptable?(nil)).to be false
    end

    it 'accepts a list of types that includes a known one' do
      expect(described_class.acceptable?(%w[Thing Article])).to be true
    end
  end

  describe '.content' do
    it 'keeps the content of a Note' do
      expect(described_class.content('type' => 'Note', 'content' => '<p>hi</p>', 'name' => 'x')).to eq('<p>hi</p>')
    end

    it 'builds title, summary and link for a converted type' do
      data = { 'type' => 'Article', 'id' => 'https://blog.example/?p=1', 'name' => 'Title', 'summary' => '<p>Lead</p>',
               'content' => '<p>body</p>', 'url' => 'https://blog.example/title' }

      expect(described_class.content(data)).to eq(
        "<p><strong>Title</strong></p>\n\n<p>Lead</p>\n\n" \
        '<p><a href="https://blog.example/title" rel="nofollow noopener" target="_blank">https://blog.example/title</a></p>'
      )
    end

    it 'falls back to the language maps and to the id' do
      data = { 'type' => 'Page', 'id' => 'https://forum.example/post/1', 'nameMap' => { 'ja' => 'Topic' } }

      expect(described_class.content(data)).to eq(
        "<p><strong>Topic</strong></p>\n\n" \
        '<p><a href="https://forum.example/post/1" rel="nofollow noopener" target="_blank">https://forum.example/post/1</a></p>'
      )
    end

    it 'keeps the character references of a summary without tags' do
      data = { 'type' => 'Article', 'id' => 'https://blog.example/2', 'summary' => 'Tea &amp; cake [&hellip;]' }

      expect(described_class.content(data)).to start_with("<p>Tea &amp; cake [&hellip;]</p>\n\n")
    end

    it 'does not link to a url that is not http(s)' do
      data = { 'type' => 'Article', 'id' => 'https://blog.example/1', 'url' => 'javascript:alert(1)' }

      expect(described_class.content(data)).to include('href="https://blog.example/1"')
    end
  end

  describe '.summary' do
    it 'keeps the content warning of a Note and drops the summary of a converted type' do
      expect(described_class.summary('type' => 'Note', 'summary' => 'cw')).to eq('cw')
      expect(described_class.summary('type' => 'Article', 'summary' => 'lead')).to be_nil
    end
  end

  describe '.page_url' do
    it 'prefers the HTML page among several links' do
      url = [
        { 'type' => 'Link', 'mediaType' => 'video/mp4', 'href' => 'https://video.example/files/1.mp4' },
        { 'type' => 'Link', 'mediaType' => 'text/html', 'href' => 'https://video.example/w/1' }
      ]

      expect(described_class.page_url(url)).to eq('https://video.example/w/1')
    end

    it 'takes a plain string' do
      expect(described_class.page_url('https://blog.example/a')).to eq('https://blog.example/a')
    end
  end
end
