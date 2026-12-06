# frozen_string_literal: true

require 'rails_helper'

# URLのすぐ後ろに書いた句読点や閉じ括弧は、リンクに含めない
RSpec.describe TextLinkingHelper, type: :helper do
  def hrefs(text)
    Nokogiri::HTML5.fragment(helper.auto_link_urls(text)).css('a').pluck('href')
  end

  def text_of(text)
    Nokogiri::HTML5.fragment(helper.auto_link_urls(text)).text
  end

  it 'leaves the punctuation that ends a sentence out of the link' do
    expect(hrefs('Check out https://site.example!')).to eq(['https://site.example'])
    expect(hrefs('See https://site.example/page, then https://site.example/next.')).to eq(%w[https://site.example/page https://site.example/next])
    expect(hrefs('Is it https://site.example/page?')).to eq(['https://site.example/page'])
  end

  it 'leaves Japanese punctuation and closing brackets out of the link' do
    expect(hrefs('詳しくは https://site.example/page。')).to eq(['https://site.example/page'])
    expect(hrefs('こちら(https://site.example/page)、または「https://site.example/next」')).to eq(%w[https://site.example/page https://site.example/next])
    expect(hrefs('こちら（https://site.example/page）！')).to eq(['https://site.example/page'])
  end

  it 'keeps the characters it left out as text after the link' do
    expect(text_of('詳しくは https://site.example/page。')).to eq('詳しくは site.example/page。')
    expect(text_of('(see www.site.example/a).')).to eq('(see www.site.example/a).')
  end

  it 'keeps punctuation inside a URL, a query, a fragment and a pair of parentheses' do
    urls = %w[https://site.example/a.b/c,d;e?x=1&y=2.5#top https://site.example/wiki/Ruby_(language)
              https://site.example/path/ https://site.example/?q=a+b:c]

    urls.each { |url| expect(hrefs("before #{url} after")).to eq([url]) }
    expect(hrefs('(https://site.example/wiki/Ruby_(language))')).to eq(['https://site.example/wiki/Ruby_(language)'])
  end

  it 'saves and delivers the owner\'s post with the link ending before the punctuation' do
    status = create(:activity_pub_object, actor: create(:actor, local: true), content: '詳しくは https://site.example/page。')

    link = Nokogiri::HTML5.fragment(status.reload.content).at_css('a')
    expect(link['href']).to eq('https://site.example/page')
    expect(Nokogiri::HTML5.fragment(status.to_activitypub['content']).at_css('a')['href']).to eq('https://site.example/page')
    expect(helper.extract_urls_from_content('読んだ https://site.example/page。')).to eq(['https://site.example/page'])
  end

  it 'keeps one level of nested parentheses inside a URL' do
    expect(hrefs('see https://site.example/a(b(c)d)e now')).to eq(['https://site.example/a(b(c)d)e'])
    expect(hrefs('(https://site.example/a(b(c)d))')).to eq(['https://site.example/a(b(c)d)'])
  end

  it 'does not take a quotation mark written as an HTML entity for a part of the URL when it looks for previews' do
    content = '<p>&quot;https://site.example/a&quot; and &#39;https://site.example/b?x=1&amp;y=2&#39;</p>'

    expect(helper.extract_urls_from_content(content)).to eq(%w[https://site.example/a https://site.example/b?x=1&y=2])
  end

  it 'reads long runs of punctuation and parentheses after a URL in a time that grows with their length' do
    text = "https://site.example/#{'.' * 50_000} https://site.example/#{'(' * 20_000} https://site.example/#{'(a(b)' * 10_000}"

    links = Timeout.timeout(30) { hrefs(text) }

    expect(links).to eq(%w[https://site.example/ https://site.example/ https://site.example/])
  end
end
