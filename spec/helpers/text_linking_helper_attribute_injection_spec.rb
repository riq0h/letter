# frozen_string_literal: true

require 'rails_helper'

# 属性値の中の > の後ろにあるURL・メンション・ハッシュタグをリンクにすると、
# 属性が途中で閉じて、別の属性やタグを書き込めてしまう。リンクにするのはテキストの部分だけ
RSpec.describe TextLinkingHelper, type: :helper do
  let(:base_url) { Rails.application.config.activitypub.base_url }
  let(:titles) do
    {
      url: 'x>https://a.example/onmouseover=alert(1)//',
      mention: '> @mallory@host.example',
      hashtag: '> #tag'
    }
  end

  def span_with_title(title)
    %(<span title="#{title}">hi</span>)
  end

  # 許可リストに無い title は無害化で消える。その中身がリンクや別の属性になっていないこと
  def expect_span_untouched(html)
    fragment = Nokogiri::HTML5.fragment(html)
    span = fragment.at_css('span')

    expect(span.attribute_nodes).to be_empty
    expect(span.text).to eq('hi')
    expect(fragment.css('a')).to be_empty
    expect(fragment.css('[onmouseover]')).to be_empty
  end

  describe '#auto_link_urls' do
    it 'does not link a URL, a mention or a hashtag inside an attribute value' do
      titles.each_value do |title|
        expect_span_untouched(helper.auto_link_urls(span_with_title(title)))
      end
    end

    it 'still links the text next to such an attribute' do
      html = "#{span_with_title(titles[:url])} https://b.example/page @alice@host.example #topic"
      fragment = Nokogiri::HTML5.fragment(helper.auto_link_urls(html))

      expect(fragment.at_css('span').attribute_nodes).to be_empty
      expect(fragment.css('a').pluck('href')).to eq(
        ['https://b.example/page', 'https://host.example/users/alice', "#{base_url}/tags/topic"]
      )
    end

    it 'links text nodes but leaves existing links alone' do
      html = '<p>See https://new.example/a and <a href="https://old.example/@bob@host.example">https://old.example/@bob@host.example #x</a></p>'
      fragment = Nokogiri::HTML5.fragment(helper.auto_link_urls(html))

      expect(fragment.css('a').pluck('href')).to eq(['https://new.example/a', 'https://old.example/@bob@host.example'])
      expect(fragment.css('a').last.text).to eq('https://old.example/@bob@host.example #x')
    end

    it 'keeps a mention-like part of a plain-text URL inside the link target' do
      result = helper.auto_link_urls('https://social.example/@bob@host.example is a profile')
      fragment = Nokogiri::HTML5.fragment(result)

      expect(fragment.css('a').pluck('href')).to eq(['https://social.example/@bob@host.example'])
      expect(result).not_to include('h-card')
    end

    it 'escapes plain text around links' do
      result = helper.auto_link_urls(%(say "https://a.example/x" & #tag))

      expect(result).to include('say &quot;<a href="https://a.example/x"', %(</a>&quot; &amp; <a href="#{base_url}/tags/tag"))
    end
  end

  describe '#parse_content_for_frontend' do
    it 'does not add attributes or tags to a remote post body' do
      titles.each_value do |title|
        expect_span_untouched(helper.send(:parse_content_for_frontend, span_with_title(title)))
      end
    end
  end

  describe 'HTML nested too deeply to parse' do
    let(:nested_html) { "#{'<span>' * 600}:blobcat: <img src=x onerror=alert(1)> https://a.example/#{'</span>' * 600}" }

    before do
      create(:custom_emoji, :remote, shortcode: 'blobcat', domain: 'remote.example',
                                     image_url: 'https://remote.example/blobcat.png')
    end

    it 'is returned as text by auto_link_urls' do
      result = helper.auto_link_urls(nested_html)

      expect(Nokogiri::HTML5.fragment(result).css('*')).to be_empty
      expect(result).to start_with('&lt;span&gt;')
    end

    it 'is returned as text by parse_content_for_frontend' do
      ["<p>#{nested_html}</p>", nested_html].each do |html|
        result = helper.send(:parse_content_for_frontend, html, domain: 'remote.example')

        # 絵文字の画像のほかに要素は無い
        expect(Nokogiri::HTML5.fragment(result).css('*:not(img.custom-emoji)')).to be_empty
        expect(result).to include('&lt;span&gt;', '&lt;img src=x onerror=alert(1)&gt;')
      end
    end
  end

  describe '#link_html' do
    it 'shortens split URL links and normalizes mention cards' do
      html = '<p><span class="h-card"><a href="https://host.example/@alice" class="u-url mention">@<span>alice</span></a></span> ' \
             '<a href="https://news.example/a/long/path"><span class="invisible">https://</span>' \
             '<span class="ellipsis">news.example/a/lo</span><span class="invisible">ng/path</span></a></p>'

      expect(helper.send(:link_html, html)).to eq(
        '<p><a href="https://host.example/@alice" class="h-card u-url mention"><span class="p-nickname">@alice</span></a> ' \
        '<a href="https://news.example/a/long/path">news.example/a/lo...</a></p>'
      )
    end

    it 'does not link a URL, a mention or a hashtag inside an attribute value' do
      titles.each_value do |title|
        span = Nokogiri::HTML5.fragment(helper.send(:link_html, span_with_title(title))).at_css('span')

        expect(span.attribute_nodes.map(&:name)).to eq(['title'])
        expect(span['title']).to eq(title)
        expect(span.css('a')).to be_empty
      end
    end

    it 'returns the input as is when there is nothing to link' do
      html = '<p>it&#39;s<br />fine</p>'

      expect(helper.send(:link_html, html)).to equal(html)
    end
  end

  describe '#display_name_for_frontend' do
    before do
      create(:custom_emoji, :remote, shortcode: 'blobcat', domain: 'remote.example',
                                     image_url: 'https://remote.example/blobcat.png')
    end

    it 'shows markup in a display name as text' do
      titles.each_value do |title|
        name = span_with_title(title)
        fragment = Nokogiri::HTML5.fragment(helper.send(:display_name_for_frontend, name))

        expect(fragment.css('*')).to be_empty
        expect(fragment.text).to eq(name)
      end
    end

    it 'renders custom emoji and nothing else' do
      result = helper.send(:display_name_for_frontend, 'Alice <3 :blobcat: https://a.example/', domain: 'remote.example')
      fragment = Nokogiri::HTML5.fragment(result)

      expect(fragment.css('*').map(&:name)).to eq(['img'])
      expect(fragment.at_css('img.custom-emoji')['src']).to eq('https://remote.example/blobcat.png')
      expect(fragment.text).to eq('Alice <3  https://a.example/')
    end
  end
end
