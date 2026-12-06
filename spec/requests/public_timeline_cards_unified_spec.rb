# frozen_string_literal: true

require 'rails_helper'

# 公開ページのタイムラインは、1ページ目も続きのページも、同じ投稿カードで出す
RSpec.describe 'Post cards on the first and the following pages', type: :request do
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:author) do
    create(:actor, :remote, username: 'bob', domain: 'remote.example', ap_id: 'https://remote.example/users/bob',
                            inbox_url: 'https://remote.example/users/bob/inbox')
  end
  let(:tag) { Tag.find_or_create_by_display_name('photo') }

  def card_html(path, params = {})
    get path, params: params
    expect(response).to have_http_status(:ok)
    response.parsed_body.css('article').map(&:to_html)
  end

  describe 'the tag page' do
    let!(:newer) do
      create(:activity_pub_object, :remote, actor: author, content: '<p>newer #photo</p>',
                                            url: 'https://remote.example/@bob/2')
    end
    let!(:older) do
      create(:activity_pub_object, :remote, actor: author, content: '<p>older #photo</p>',
                                            url: 'https://remote.example/@bob/1',
                                            id: Letter::Snowflake.generate_at(1.day.ago, sequence: 0))
    end

    before { [newer, older].each { |post| ObjectTag.create!(object: post, tag: tag) } }

    it 'opens the page of the post on the server of the author on a following page too' do
      get tag_path('photo'), params: { max_id: "post_#{newer.id}" }

      links = response.parsed_body.css('article a').pluck('href')
      expect(links).to include('https://remote.example/@bob/1', 'https://remote.example/users/bob')
      expect(links).not_to include(older.ap_id)
    end

    it 'renders a post the same way on the first page and on a following page' do
      first_page = card_html(tag_path('photo')).find { |html| html.include?('older') }
      following_page = card_html(tag_path('photo'), max_id: "post_#{newer.id}").find { |html| html.include?('older') }

      expect(first_page).to be_present
      expect(first_page).to eq(following_page)
    end
  end

  describe 'the top page' do
    it 'renders a boost of a post of another server with the shared card and the address of the post' do
      boosted = create(:activity_pub_object, :remote, actor: author, content: '<p>boosted words</p>',
                                                      url: 'https://remote.example/@bob/3')
      Reblog.create!(actor: owner, object: boosted)

      get root_path

      article = response.parsed_body.at_css('article')
      expect(article.at_css('.post-card-content-text').text).to include('boosted words')
      expect(article.css('a').pluck('href')).to include('https://remote.example/@bob/3')
      expect(article.text).to include('再投稿')
    end

    it 'shows one loading indicator when there are more posts' do
      create_list(:activity_pub_object, 31, :note, actor: owner, local: true, visibility: 'public')

      get root_path

      expect(response.parsed_body.css('turbo-frame[loading="lazy"] svg').size).to eq(1)
    end
  end
end
