# frozen_string_literal: true

require 'rails_helper'

# 公開ページはHTMLだけを出す。ほかの形式(.json の拡張子や Accept: application/json)で求められても、エラー(500)にしない
RSpec.describe 'Public pages asked for in a format other than HTML', type: :request do
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:json) { { 'Accept' => 'application/json' } }

  # curl などの既定の Accept(*/*)、他サーバが ActivityPub の取得に使う Accept、スクリプトとしての要求には、
  # レイアウト付きのHTMLの404ページを返す
  def expect_not_found_page_for_other_clients(path)
    ['*/*', 'application/activity+json', 'text/javascript'].each do |accept|
      get path, headers: { 'Accept' => accept }

      expect(response).to have_http_status(:not_found), accept
      expect(response.media_type).to eq('text/html'), accept
      expect(response.body).to include('<html', '404'), accept
    end
  end

  def public_post(**attributes)
    create(:activity_pub_object, :note, actor: owner, local: true, visibility: 'public', **attributes)
  end

  describe 'a tag that does not exist' do
    it 'answers 404 in JSON to a .json address' do
      get '/tags/nosuchtag.json'

      expect(response).to have_http_status(:not_found)
      expect(response.media_type).to eq('application/json')
      expect(response.parsed_body).to eq('error' => 'Not Found')
    end

    it 'answers 404 in JSON to a request that accepts JSON' do
      get '/tags/nosuchtag', headers: json

      expect(response).to have_http_status(:not_found)
      expect(response.parsed_body).to eq('error' => 'Not Found')
    end

    it 'answers with the 404 page to any other format' do
      ['/tags/nosuchtag.xml', '/tags/nosuchtag.rss', '/tags/nosuchtag.unknown'].each do |path|
        get path

        expect(response).to have_http_status(:not_found), path
        expect(response.media_type).to eq('text/html'), path
        expect(response.body).to include('<html', '404'), path
      end

      get '/tags/nosuchtag', headers: { 'Accept' => 'image/png' }

      expect(response).to have_http_status(:not_found)
      expect(response.media_type).to eq('text/html')
      expect(response.body).to include('<html', '404')
    end

    it 'answers with the 404 page to a browser' do
      get '/tags/nosuchtag', headers: { 'Accept' => 'text/html,application/xhtml+xml,*/*;q=0.8' }

      expect(response).to have_http_status(:not_found)
      expect(response.media_type).to eq('text/html')
      expect(response.body).to include('<h1', '404')
    end

    it 'answers with the 404 page to curl and to other servers' do
      expect_not_found_page_for_other_clients('/tags/nosuchtag')
    end
  end

  describe 'a profile that does not exist' do
    it 'answers 404 in JSON to a request for JSON' do
      get '/@nobody.json'

      expect(response).to have_http_status(:not_found)
      expect(response.parsed_body).to eq('error' => 'Not Found')

      get '/@nobody', headers: json

      expect(response).to have_http_status(:not_found)
      expect(response.parsed_body).to eq('error' => 'Not Found')
    end

    it 'answers with the 404 page to a browser' do
      get '/@nobody', headers: { 'Accept' => 'text/html,application/xhtml+xml,*/*;q=0.8' }

      expect(response).to have_http_status(:not_found)
      expect(response.media_type).to eq('text/html')
      expect(response.body).to include('<h1', '404')
    end

    it 'answers with the 404 page to curl and to other servers' do
      expect_not_found_page_for_other_clients('/@nobody')
    end
  end

  describe 'a page that exists' do
    let!(:status) { public_post(content: 'お茶の話 #tea', published_at: 2.hours.ago) }
    let(:max_id) { "post_#{public_post(content: '新しい投稿', published_at: 1.hour.ago).id}" }

    it 'answers 406 to a request for the following posts in JSON' do
      ["/?max_id=#{max_id}", "/@owner?max_id=#{max_id}", "/tags/tea?max_id=#{max_id}", '/search/index?q=tea&offset=30'].each do |path|
        get path, headers: json

        expect(response).to have_http_status(:not_acceptable), path
      end
    end

    it 'answers 406 to a request for the embedded post in JSON' do
      get "/@owner/#{status.id}/embed.json"

      expect(response).to have_http_status(:not_acceptable)
    end

    it 'still returns the following posts to the page itself' do
      get "/tags/tea?max_id=#{max_id}", headers: { 'Accept' => 'text/html, application/xhtml+xml' }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include('お茶の話')
    end
  end

  it 'answers 406 to a failed login sent to a .json address' do
    post '/login.json', params: { username: owner.username, password: 'wrong' }

    expect(response).to have_http_status(:not_acceptable)
  end
end
