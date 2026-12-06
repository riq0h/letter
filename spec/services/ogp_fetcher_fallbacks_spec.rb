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

  it 'drops an image that is not an http(s) URL' do
    expect(parse('<meta property="og:image" content="data:image/png;base64,AAAA">')).not_to have_key(:image)
  end
end
