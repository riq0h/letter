# frozen_string_literal: true

require 'rails_helper'

# 公開ページに出す本文は、APIと同じ許可リスト(MastodonのMASTODON_STRICT)に絞る。
# 絵文字の画像だけは、無害化の後で、このサーバが知っているURLで差し込む
RSpec.describe ApplicationHelper, type: :helper do
  let(:base_url) { Rails.application.config.activitypub.base_url }

  before do
    create(:custom_emoji, :remote, shortcode: 'blobcat', domain: 'remote.example',
                                   image_url: 'https://remote.example/blobcat.png')
  end

  def render_content(text, **)
    Nokogiri::HTML5.fragment(helper.send(:parse_content_for_frontend, text, domain: 'remote.example', **))
  end

  describe 'a remote post' do
    let(:html) do
      '<div class="fixed inset-0"><h1 class="text-4xl">Big</h1>' \
        '<p class="text-4xl hidden quote-inline">text <span class="sr-only h-card">name</span></p>' \
        '<img src="https://tracker.example/pixel.gif" width="1" height="1">' \
        '<a href="https://other.example/page" rel="me opener tag" target="_self" class="mention text-4xl" title="t">link</a></div>'
    end

    it 'drops images, headings, div and the classes of the site stylesheet' do
      fragment = render_content(html)

      expect(fragment.css('img, div, h1')).to be_empty
      expect(fragment.at_css('p > strong').text).to eq('Big')
      expect(fragment.css('[class]').pluck('class')).to contain_exactly('quote-inline', 'h-card', 'mention')
      expect(fragment.text).to include('text name')
    end

    it 'opens links in a new tab without rel="me" or other attributes' do
      link = render_content(html).at_css('a')

      expect(link.attribute_nodes.map(&:name)).to contain_exactly('href', 'rel', 'target', 'class')
      expect(link['href']).to eq('https://other.example/page')
      expect(link['rel'].split).to contain_exactly('tag', 'nofollow', 'noopener')
      expect(link['target']).to eq('_blank')
    end

    it 'turns a link with a scheme other than http(s) into text' do
      fragment = render_content('<p><a href="javascript:alert(1)">click</a> <a href="/relative">here</a></p>')

      expect(fragment.css('a')).to be_empty
      expect(fragment.text).to eq('click here')
    end

    it 'renders a custom emoji from the stored URL, not from the URL in the post' do
      fragment = render_content('<p>hi <img class="custom-emoji" alt=":blobcat:" src="https://tracker.example/e.png"> :blobcat:</p>')

      expect(fragment.css('img').pluck('src')).to eq(['https://remote.example/blobcat.png'] * 2)
      expect(fragment.css('img').pluck('class').uniq).to eq(['custom-emoji'])
    end

    it 'keeps a link to this server in the same tab' do
      link = render_content(%(<p><a href="#{base_url}/tags/ruby" class="mention hashtag" rel="tag">#<span>ruby</span></a></p>)).at_css('a')

      expect(link['target']).to be_nil
      expect(link['rel'].split).to contain_exactly('tag', 'nofollow', 'noopener')
    end
  end

  describe 'a local post' do
    it 'links plain text and renders custom emoji' do
      fragment = render_content("hello :blobcat: #ruby\nhttps://other.example/a")

      expect(fragment.css('img.custom-emoji').pluck('src')).to eq(['https://remote.example/blobcat.png'])
      expect(fragment.css('a').pluck('href')).to eq(["#{base_url}/tags/ruby", 'https://other.example/a'])
      expect(fragment.css('br').size).to eq(1)
    end

    it 'limits markup written in the post to the allowlist' do
      fragment = render_content('hello <b class="text-4xl">bold</b> <img src="https://tracker.example/pixel.gif"> #ruby :blobcat:')

      expect(fragment.css('*').map(&:name)).to eq(%w[b a span img])
      expect(fragment.at_css('b').attribute_nodes).to be_empty
      expect(fragment.at_css('a.hashtag')['target']).to be_nil
      expect(fragment.at_css('img')['src']).to eq('https://remote.example/blobcat.png')
    end
  end

  describe 'a profile note (link_text: true)' do
    it 'links the text of an HTML note and renders custom emoji' do
      fragment = render_content('<p>see https://other.example/a :blobcat: <a href="https://old.example/" rel="me">old</a></p>', link_text: true)

      expect(fragment.css('a').pluck('href')).to eq(['https://other.example/a', 'https://old.example/'])
      expect(fragment.css('a').pluck('rel').join(' ')).not_to include('me')
      expect(fragment.css('img.custom-emoji').size).to eq(1)
    end
  end

  describe '#auto_link_urls (feeds and delivered posts)' do
    it 'limits HTML to the allowlist' do
      fragment = Nokogiri::HTML5.fragment(helper.auto_link_urls('<p class="hidden">a <img src="https://tracker.example/p.gif"> https://other.example/a</p>'))

      expect(fragment.css('img, [class]')).to be_empty
      expect(fragment.at_css('a')['href']).to eq('https://other.example/a')
      expect(fragment.at_css('a')['rel'].split).to contain_exactly('nofollow', 'noopener')
    end
  end
end
