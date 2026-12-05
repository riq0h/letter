# frozen_string_literal: true

require 'rails_helper'

# 投稿のページのURL(/@user/:id)を他サーバの検索欄に貼っても見つかるように、ActivityPubの取得には投稿のJSONを返す
RSpec.describe 'Post page for ActivityPub clients', type: :request do
  let(:actor) { create(:actor, username: 'rin', password: 'correct-horse-battery') }
  let(:post_object) { create(:activity_pub_object, :note, actor: actor, local: true, content: 'Hello', visibility: 'public') }

  # application/activity+json は parsed_body が解釈しない
  def json_body
    JSON.parse(response.body) # rubocop:disable Rails/ResponseParsedBody
  end

  it 'answers an ActivityPub request with the post itself' do
    get "/@rin/#{post_object.id}", headers: { 'Accept' => 'application/activity+json' }

    expect(response).to have_http_status(:ok)
    expect(response.media_type).to eq('application/activity+json')
    expect(json_body).to include('id' => post_object.ap_id, 'type' => 'Note')
    expect(response.headers['Vary']).to include('Accept')
  end

  it 'also answers the JSON-LD media type that Mastodon asks for' do
    get "/@rin/#{post_object.id}",
        headers: { 'Accept' => 'application/ld+json; profile="https://www.w3.org/ns/activitystreams"' }

    expect(json_body['id']).to eq(post_object.ap_id)
  end

  it 'keeps the HTML page for browsers and link preview bots, and points to the JSON from it' do
    get "/@rin/#{post_object.id}", headers: { 'Accept' => 'text/html', 'User-Agent' => 'Mastodon/5.0.0 (http.rb; +https://other.example/) Bot' }

    expect(response.media_type).to eq('text/html')
    expect(response.body).to include(%(<link rel="alternate" type="application/activity+json" href="#{post_object.ap_id}">))
  end

  it 'does not hand a followers-only post to other servers, even when its author is logged in' do
    private_post = create(:activity_pub_object, :note, actor: actor, local: true, visibility: 'private')
    post '/login', params: { username: 'rin', password: 'correct-horse-battery' }

    get "/@rin/#{private_post.id}", headers: { 'Accept' => 'application/activity+json' }

    expect(response).to have_http_status(:not_found)
    expect(response.body).not_to include(private_post.ap_id)
  end

  it 'keeps the HTML page for a request that accepts anything' do
    get "/@rin/#{post_object.id}", headers: { 'Accept' => '*/*' }

    expect(response.media_type).to eq('text/html')
  end

  it 'says that the answer depends on Accept also when the post is not found' do
    get '/@rin/1', headers: { 'Accept' => 'application/activity+json' }

    expect(response).to have_http_status(:not_found)
    expect(response.headers['Vary']).to include('Accept')
  end

  it 'points to the account JSON from the profile page, which also depends on Accept' do
    account_id = actor.ap_id

    get '/@rin', headers: { 'Accept' => 'text/html' }

    expect(response.body).to include(%(<link rel="alternate" type="application/activity+json" href="#{account_id}">))
    expect(response.headers['Vary']).to include('Accept')
  end
end
