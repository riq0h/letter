# frozen_string_literal: true

require 'rails_helper'

# フォロワー・フォロー中のコレクションは、件数だけを返す。中身を出さないのに空の orderedItems を付けると、
# 件数と中身が合わず、0人と読む実装がある(Mastodonは一覧を隠すとき、件数だけを返す)
RSpec.describe 'Followers and following collections', type: :request do
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:headers) { { 'Accept' => 'application/activity+json' } }
  let(:body) { JSON.parse(response.body) } # rubocop:disable Rails/ResponseParsedBody

  before { owner.update_columns(followers_count: 1, following_count: 2) }

  it 'gives the number of followers without an empty list' do
    get "/users/#{owner.username}/followers", headers: headers

    expect(response).to have_http_status(:ok)
    expect(response.media_type).to eq('application/activity+json')
    expect(body).to include('type' => 'OrderedCollection', 'totalItems' => 1, 'id' => "#{owner.ap_id}/followers")
    expect(body.keys).not_to include('orderedItems', 'first')
  end

  it 'gives the number of followed accounts without an empty list' do
    get "/users/#{owner.username}/following", headers: headers

    expect(body).to include('totalItems' => 2, 'id' => "#{owner.ap_id}/following")
    expect(body.keys).not_to include('orderedItems', 'first')
  end

  it 'answers 404 for an unknown account' do
    get '/users/nobody/followers', headers: headers

    expect(response).to have_http_status(:not_found)
  end
end
