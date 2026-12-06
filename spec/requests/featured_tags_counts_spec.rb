# frozen_string_literal: true

require 'rails_helper'

# 注目のハッシュタグは、Mastodonと同じ形(url・文字列の件数・日付だけの最終日時)で返し、
# 件数と最終日時は投稿のたびに数え直す(数えるのは公開・未収載の投稿だけ)
RSpec.describe 'Featured tags', type: :request do
  let(:user) { create(:actor, username: 'owner', local: true) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback', confidential: false)
  end
  let(:token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application, scopes: 'read write',
                                    expires_in: 2.hours)
  end
  let(:auth) { { 'Authorization' => "Bearer #{token.token}" } }
  let(:tag) { Tag.find_or_create_by!(name: 'tea') }

  def post_with_tag(visibility: 'public', published_at: Time.current)
    status = create(:activity_pub_object, actor: user, visibility: visibility, published_at: published_at, content: '<p>tea time</p>')
    ObjectTag.create!(object: status, tag: tag)
    status
  end

  def featured
    get "/api/v1/accounts/#{user.id}/featured_tags", headers: auth
    response.parsed_body.first
  end

  it 'returns the entity in the Mastodon form' do
    post_with_tag(published_at: Time.zone.parse('2026-11-30 10:00'))

    post '/api/v1/featured_tags', params: { name: 'tea' }, headers: auth

    expect(response.parsed_body).to include(
      'name' => 'tea', 'url' => "#{Rails.application.config.activitypub.base_url}/tags/tea",
      'statuses_count' => '1', 'last_status_at' => '2026-11-30'
    )
  end

  it 'counts posts made and removed after the tag was featured' do
    post '/api/v1/featured_tags', params: { name: 'tea' }, headers: auth
    expect(featured['statuses_count']).to eq('0')

    first = post_with_tag(published_at: Time.zone.parse('2026-12-01 09:00'))
    post_with_tag(published_at: Time.zone.parse('2026-12-03 09:00'))
    expect(featured).to include('statuses_count' => '2', 'last_status_at' => '2026-12-03')

    first.destroy!
    expect(featured['statuses_count']).to eq('1')
  end

  it 'does not count private posts and direct messages' do
    post '/api/v1/featured_tags', params: { name: 'tea' }, headers: auth

    post_with_tag(visibility: 'private')
    post_with_tag(visibility: 'direct')

    expect(featured).to include('statuses_count' => '0', 'last_status_at' => nil)
  end
end
