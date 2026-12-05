# frozen_string_literal: true

require 'rails_helper'

# スコープは「どれか1つ」を持っていればよく、足りないときの応答は1回だけ(Doorkeeper・Mastodonと同じ)
RSpec.describe 'OAuth scope checks' do # rubocop:disable RSpec/DescribeClass
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback', confidential: false)
  end
  let(:status) { create(:activity_pub_object, actor: owner, local: true, visibility: 'public') }

  def auth(scopes)
    token = Doorkeeper::AccessToken.create!(resource_owner_id: owner.id, application: application, scopes: scopes,
                                            expires_in: 2.hours)
    { 'Authorization' => "Bearer #{token.token}" }
  end

  it 'follows and unfollows a tag with the scopes a usual client asks for' do
    post '/api/v1/tags/cats/follow', headers: auth('read write follow push')
    expect(response).to have_http_status(:ok)

    post '/api/v1/tags/cats/unfollow', headers: auth('read write follow push')
    expect(response).to have_http_status(:ok)
  end

  it 'answers a single 403 and does not follow the tag without a write scope' do
    post '/api/v1/tags/cats/follow', headers: auth('read')

    expect(response).to have_http_status(:forbidden)
    expect(owner.followed_tags.count).to eq(0)
  end

  it 'accepts the granular scope alone' do
    post "/api/v1/statuses/#{status.id}/bookmark", headers: auth('write:bookmarks')
    expect(response).to have_http_status(:ok)

    get "/api/v1/statuses/#{status.id}/source", headers: auth('read:statuses')
    expect(response).to have_http_status(:ok)
  end

  it 'refuses a bookmark without a write scope' do
    post "/api/v1/statuses/#{status.id}/bookmark", headers: auth('read')

    expect(response).to have_http_status(:forbidden)
    expect(owner.bookmarks.count).to eq(0)
  end
end
