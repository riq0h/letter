# frozen_string_literal: true

require 'rails_helper'

# ハッシュタグは、どのAPIでも同じ形で返す。名前は投稿に書かれた表記(display_name)、URLは名前をエンコードしたもの
# (Mastodonの REST::TagSerializer と同じ)
RSpec.describe 'Hashtag entities', type: :request do
  let(:user) { create(:actor, username: 'owner', local: true) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback', confidential: false)
  end
  let(:token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application, scopes: 'read write follow',
                                    expires_in: 2.hours)
  end
  let(:auth) { { 'Authorization' => "Bearer #{token.token}" } }
  let(:base_url) { Rails.application.config.activitypub.base_url }
  let!(:rails_tag) { Tag.create!(name: 'rails', display_name: 'Rails') }
  let!(:japanese_tag) { Tag.create!(name: '日本語') }
  let(:japanese_url) { "#{base_url}/tags/#{ERB::Util.url_encode('日本語')}" }

  it 'returns the written form and the same URL from followed tags' do
    user.followed_tags.create!(tag: rails_tag)

    get '/api/v1/followed_tags', headers: auth

    expect(response.parsed_body.first).to include('id' => rails_tag.id.to_s, 'name' => 'Rails',
                                                  'url' => "#{base_url}/tags/rails", 'following' => true)
  end

  it 'returns the same entity from the tag API and the search' do
    get "/api/v1/tags/#{ERB::Util.url_encode('日本語')}", headers: auth
    tag_entity = response.parsed_body

    get '/api/v2/search', params: { q: '#日本', type: 'hashtags' }, headers: auth
    searched = response.parsed_body['hashtags'].first

    expect(tag_entity).to include('name' => '日本語', 'url' => japanese_url, 'following' => false)
    expect(searched.except('following')).to eq(tag_entity.except('following'))
  end

  it 'encodes the URL of the tags on a status' do
    status = create(:activity_pub_object, actor: user, content: '<p>#日本語 #Rails</p>')
    expect(status.tags).to contain_exactly(japanese_tag, rails_tag)

    get "/api/v1/statuses/#{status.id}", headers: auth

    expect(response.parsed_body['tags']).to contain_exactly(
      { 'name' => '日本語', 'url' => japanese_url }, { 'name' => 'Rails', 'url' => "#{base_url}/tags/rails" }
    )
  end
end
