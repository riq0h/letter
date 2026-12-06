# frozen_string_literal: true

require 'rails_helper'

# 自己紹介に引用符で囲んで書いたURLは、引用符を含めずにリンクにする
RSpec.describe 'A URL written inside quotation marks in the profile note', type: :request do
  let(:owner) { create(:actor, username: 'owner', local: true) }

  def note_of(text)
    owner.update!(note: text)
    get "/api/v1/accounts/#{owner.id}"

    expect(response).to have_http_status(:ok)
    Nokogiri::HTML5.fragment(response.parsed_body['note'])
  end

  it 'links the URL without the quotation marks and leaves nothing behind the link' do
    note = note_of(%(My site is "https://site.example/a" and 'https://site.example/b'.))

    expect(note.css('a').pluck('href')).to eq(%w[https://site.example/a https://site.example/b])
    expect(note.text).to eq(%(My site is "site.example/a" and 'site.example/b'.))
  end

  it 'keeps an ampersand of the query in the link and one after the URL outside of it' do
    note = note_of("https://site.example/search?a=1&b=2 & more\nnext line")

    expect(note.css('a').pluck('href')).to eq(['https://site.example/search?a=1&b=2'])
    expect(note.text).to eq('site.example/search?a=1&b=2 & morenext line')
    expect(note.css('br').size).to eq(1)
  end
end
