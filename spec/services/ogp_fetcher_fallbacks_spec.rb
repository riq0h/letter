# frozen_string_literal: true

require 'rails_helper'

# リンクプレビューの題名・説明・画像の読み取り: 空の値は次の候補へ進み、相対の画像URLはページのURLから解決する
RSpec.describe OgpFetcher do
  def parse(head, url = 'https://news.example:8443/articles/2026/story.html')
    described_class.new.send(:parse_ogp, "<html><head>#{head}</head></html>", url)
  end

  it 'uses the page title when og:title is empty' do
    data = parse('<meta property="og:title" content=""><title>Story of the day</title>')

    expect(data[:title]).to eq('Story of the day')
  end

  it 'uses the next description when og:description is empty' do
    data = parse('<meta property="og:description" content=" "><meta name="description" content="A summary">')

    expect(data[:description]).to eq('A summary')
  end

  it 'resolves a relative image against the page, keeping the port' do
    expect(parse('<meta property="og:image" content="img/card.png">')[:image])
      .to eq('https://news.example:8443/articles/2026/img/card.png')
    expect(parse('<meta property="og:image" content="/static/card.png">')[:image])
      .to eq('https://news.example:8443/static/card.png')
    expect(parse('<meta property="og:image" content="//cdn.example/card.png">')[:image])
      .to eq('https://cdn.example/card.png')
  end

  # URLの署名を確かめるCDNは、%2C を「,」に戻したURLを断るので、カードの画像が出なくなる
  it 'keeps an encoded comma or plus in the query of the image URL' do
    image = 'https://i.cdn.example/img/media/card.jpg?width=1200&overlay-align=bottom%2Cleft&overlay-base64=L2ltZy9z%2BYQ&s=0a1b2c'

    expect(parse(%(<meta property="og:image" content="#{image.gsub('&', '&amp;')}">))[:image]).to eq(image)
  end

  it 'encodes spaces and non-ASCII characters of the image URL' do
    expect(parse('<meta property="og:image" content="https://cdn.example/写真 1.png?名前=春 夏">')[:image])
      .to eq('https://cdn.example/%E5%86%99%E7%9C%9F%201.png?%E5%90%8D%E5%89%8D=%E6%98%A5%20%E5%A4%8F')
  end

  it 'drops an image that is not an http(s) URL' do
    expect(parse('<meta property="og:image" content="data:image/png;base64,AAAA">')).not_to have_key(:image)
  end
end
