# frozen_string_literal: true

require 'rails_helper'

# ハッシュタグのリンクは、投稿に付けるタグと同じ規則(Tag::HASHTAG_RE)で作る
RSpec.describe TextLinkingHelper, type: :helper do
  let(:tags_url) { "#{Rails.application.config.activitypub.base_url}/tags/" }

  def hashtag_links(html)
    Nokogiri::HTML5.fragment(html).css('a.hashtag').map { |link| [link['href'], link.text] }
  end

  describe '#auto_link_urls with plain text' do
    it 'ends the link at the full-width space and at Japanese punctuation' do
      result = helper.auto_link_urls("#タグ\u3000本文 #ラーメン。うまい")

      expect(hashtag_links(result)).to eq([["#{tags_url}#{ERB::Util.url_encode('タグ')}", '#タグ'],
                                           ["#{tags_url}#{ERB::Util.url_encode('ラーメン')}", '#ラーメン']])
      expect(result).to include("</a>\u3000本文")
    end

    it 'links a hashtag after a full-width space and one written with the full-width sign' do
      result = helper.auto_link_urls("本文\u3000#タグ ＃全角")

      expect(hashtag_links(result).map(&:last)).to eq(%w[#タグ #全角])
      expect(hashtag_links(result).last.first).to eq("#{tags_url}#{ERB::Util.url_encode('全角')}")
    end

    it 'does not link numbers only, a # inside a word or a URL fragment' do
      result = helper.auto_link_urls('#123 C#で issue#12 https://example.com/page#section')

      expect(hashtag_links(result)).to be_empty
    end

    it 'keeps a hyphen inside the name only' do
      result = helper.auto_link_urls('#foo-bar #foo-')

      expect(hashtag_links(result)).to eq([["#{tags_url}foo-bar", '#foo-bar'], ["#{tags_url}foo", '#foo']])
      expect(result).to include('#<span>foo</span></a>-')
    end
  end

  describe '#auto_link_urls with HTML' do
    it 'links a hashtag at the start of a paragraph' do
      result = helper.auto_link_urls('<p>line</p><p>#ruby</p>')

      expect(hashtag_links(result)).to eq([["#{tags_url}ruby", '#ruby']])
    end

    it 'leaves hashtags that are already linked' do
      linked = '<a href="https://mastodon.example/tags/ruby" class="mention hashtag" rel="tag">#<span>ruby</span></a>'
      result = helper.auto_link_urls("<p>#{linked} #rails</p>")

      expect(hashtag_links(result).first).to eq(['https://mastodon.example/tags/ruby', '#ruby'])
      expect(hashtag_links(result).last).to eq(["#{tags_url}rails", '#rails'])
    end

    it 'does not put a link into an attribute value' do
      html = '<p><img alt=" #notatag" src="https://example.com/a.png"> text</p>'

      expect(helper.auto_link_urls(html)).not_to include('tags/notatag')
    end
  end

  # #の直前は、区切った断片やテキストノードではなく文字列全体で見る。
  # URL・メンション・リンク・タグの直後を行頭とみなさない(投稿に付けるタグと同じ)
  describe '#auto_link_urls with a # right after a link or markup' do
    it 'does not link a # glued to a URL or a mention in plain text' do
      result = helper.auto_link_urls('https://x.example/#tag @alice@host.example#tag')

      expect(hashtag_links(result)).to be_empty
      expect(result).to include('href="https://x.example/#tag"')
    end

    it 'does not link a # glued to the end of a link or to a word before inline markup' do
      result = helper.auto_link_urls('<p><a href="https://x.example/">x.example</a>#tag foo<b>#bar</b></p>')

      expect(hashtag_links(result)).to be_empty
    end

    it 'links a # at the start of inline markup after a space' do
      result = helper.auto_link_urls('<p>x <b>#bar</b></p>')

      expect(hashtag_links(result)).to eq([["#{tags_url}bar", '#bar']])
    end
  end
end
