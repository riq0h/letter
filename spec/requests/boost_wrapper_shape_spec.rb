# frozen_string_literal: true

require 'rails_helper'

# ブーストは、どのAPIでも同じ形で返す。本文・添付・件数はブーストそのものには持たせず、reblog に入れた
# 元の投稿が持つ(Mastodonのブーストと同じ)
RSpec.describe 'Shape of a boost in the API', type: :request do
  let!(:user) { create(:actor, local: true) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Test App', redirect_uri: 'https://localhost', confidential: false)
  end
  let(:access_token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application,
                                    scopes: 'read write', expires_in: 2.hours)
  end
  let(:auth) { { 'Authorization' => "Bearer #{access_token.token}" } }
  let(:author) { create(:actor, :remote) }
  let(:original) do
    create(:activity_pub_object, :note, :remote, actor: author, visibility: 'unlisted', content: '<p>original text</p>',
                                                 summary: 'warning', sensitive: true, favourites_count: 3)
  end
  let!(:boost) do
    Reblog.create!(actor: user, object: original, ap_id: 'https://test.localhost/activities/boost-1').tap do |reblog|
      HomeFeedManager.add_reblog(reblog)
    end
  end

  def boost_in(path)
    get path, headers: auth
    expect(response).to have_http_status(:ok)
    response.parsed_body.find { |item| item['id'] == boost.timeline_id }
  end

  it 'returns the same boost on the profile and on the home timeline' do
    on_profile = boost_in("/api/v1/accounts/#{user.id}/statuses")
    on_home = boost_in('/api/v1/timelines/home')

    expect(on_profile).to be_present
    expect(on_profile).to eq(on_home)
  end

  it 'keeps the text, the warning, the counts and the address of the original post out of the boost itself' do
    on_profile = boost_in("/api/v1/accounts/#{user.id}/statuses")

    expect(on_profile).to include('content' => '', 'spoiler_text' => '', 'sensitive' => false, 'favourites_count' => 0,
                                  'uri' => 'https://test.localhost/activities/boost-1', 'visibility' => 'public')
    expect(on_profile['reblog']).to include('id' => original.id.to_s, 'content' => include('original text'),
                                            'spoiler_text' => 'warning', 'favourites_count' => 3,
                                            'uri' => original.ap_id, 'visibility' => 'unlisted', 'reblog' => nil)
    expect(on_profile['account']['id']).to eq(user.id.to_s)
  end

  it 'answers the boost action with the same shape' do
    another = create(:activity_pub_object, :note, :remote, actor: author, content: '<p>another text</p>')

    post "/api/v1/statuses/#{another.id}/reblog", headers: auth

    expect(response).to have_http_status(:ok)
    body = response.parsed_body
    listed = boost_in("/api/v1/accounts/#{user.id}/statuses")
    expect(body.keys).to match_array(listed.keys)
    expect(body).to include('content' => '', 'reblogs_count' => 0)
    expect(body['reblog']).to include('id' => another.id.to_s, 'reblogged' => true, 'reblogs_count' => 1)
  end
end
