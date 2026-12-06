# frozen_string_literal: true

require 'rails_helper'

# 投稿検索の検索語の解釈(空白区切りのAND、3文字未満の語、記号を含む語)
RSpec.describe SearchQuery do
  let(:actor) { create(:actor, local: true) }

  def post_with(text, **attrs)
    create(:activity_pub_object, :note, actor: actor, local: true, visibility: 'public', content: "<p>#{text}</p>", **attrs)
  end

  def search(text, **attrs)
    described_class.new(query: text, **attrs).search.to_a
  end

  it 'finds a post containing every word, even when a word is shorter than 3 characters' do
    hit = post_with('ラーメンを食べに東京まで行った')
    post_with('ラーメンを食べに大阪まで行った')

    expect(search('東京 ラーメン')).to contain_exactly(hit)
  end

  it 'finds a post when all words are shorter than 3 characters and appear apart' do
    hit = post_with('猫の写真を撮った')
    post_with('猫を見かけた')

    expect(search('写真 猫')).to contain_exactly(hit)
  end

  it 'treats a one-character word as a condition too' do
    hit = post_with('Rails 8 への移行が終わった')
    post_with('Rails 7 への移行が終わった')

    expect(search('Rails 8 移行')).to contain_exactly(hit)
  end

  it 'splits words at a full-width space' do
    hit = post_with('東京で食べたラーメンがおいしかった')

    expect(search('東京　ラーメン')).to contain_exactly(hit)
  end

  it 'searches words with dots, hyphens and FTS keywords through the same conditions' do
    hit = post_with('node.js で ANDROID 向けの e-book ビューアを書いた')
    post_with('node と js は別の話')

    expect(search('node.js ビューア')).to contain_exactly(hit)
    expect(search('ANDROID e-book')).to contain_exactly(hit)
  end

  it 'does not treat % and _ in a short word as wildcards' do
    hit = post_with('進捗は 5% くらい')
    post_with('進捗は 50 くらい')

    expect(search('5% 進捗')).to contain_exactly(hit)
  end

  it 'applies short words inside a time range as well' do
    hit = post_with('東京でラーメンを食べた')
    post_with('大阪でラーメンを食べた')

    expect(search('東京 ラーメン', since_time: 1.hour.ago, until_time: 1.hour.from_now)).to contain_exactly(hit)
    expect(search('東京 ラーメン', since_time: 3.hours.ago, until_time: 2.hours.ago)).to be_empty
  end

  it 'finds short-word-only queries inside a time range' do
    hit = post_with('猫の写真')

    expect(search('猫 写真', since_time: 1.hour.ago)).to contain_exactly(hit)
  end
end
