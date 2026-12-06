# frozen_string_literal: true

require 'rails_helper'

# タイムラインとアカウントの投稿一覧のLinkヘッダ。next は max_id、prev は min_id で、
# タイムラインは返したものがあれば必ず next を出す(Mastodonの Api::V1::Timelines::BaseController と同じ)
RSpec.describe 'Timeline paging links', type: :request do
  let!(:user) { create(:actor, local: true) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Test App', redirect_uri: 'https://localhost', confidential: false)
  end
  let(:access_token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application,
                                    scopes: 'read', expires_in: 2.hours)
  end
  let(:auth) { { 'Authorization' => "Bearer #{access_token.token}" } }
  let!(:posts) do
    [40, 30, 20, 10].map do |minutes|
      create(:activity_pub_object, :note, actor: user,
                                          id: Letter::Snowflake.generate_at(minutes.minutes.ago, sequence: 0))
    end
  end

  def link_params(rel)
    url = response.headers['Link'].to_s[/<([^>]+)>; rel="#{rel}"/, 1]
    url && Rack::Utils.parse_nested_query(URI(url).query)
  end

  def response_ids
    response.parsed_body.pluck('id')
  end

  describe 'GET /api/v1/timelines/public' do
    it 'returns the page after min_id and links to its neighbours' do
      get '/api/v1/timelines/public', params: { min_id: posts[0].id, limit: 2, local: true }, headers: auth

      expect(response_ids).to eq([posts[2].id, posts[1].id])
      expect(link_params('prev')).to eq('min_id' => posts[2].id, 'limit' => '2', 'local' => 'true')
      expect(link_params('next')).to eq('max_id' => posts[1].id, 'limit' => '2', 'local' => 'true')
    end

    it 'links to the next page even when it returned fewer than the limit' do
      get '/api/v1/timelines/public', params: { limit: 80 }, headers: auth

      expect(response_ids.size).to eq(4)
      expect(link_params('next')).to include('max_id' => posts[0].id)
    end

    it 'has no links when it returned nothing' do
      get '/api/v1/timelines/public', params: { max_id: posts[0].id }, headers: auth

      expect(response_ids).to eq([])
      expect(response.headers['Link']).to be_blank
    end
  end

  describe 'GET /api/v1/timelines/home' do
    it 'links to the newer page with min_id' do
      get '/api/v1/timelines/home', params: { limit: 2 }, headers: auth

      expect(response_ids).to eq([posts[3].id, posts[2].id])
      expect(link_params('prev')).to eq('min_id' => posts[3].id, 'limit' => '2')
      expect(link_params('next')).to eq('max_id' => posts[2].id, 'limit' => '2')
    end
  end

  describe 'GET /api/v1/accounts/:id/statuses' do
    it 'returns the posts and boosts right after min_id' do
      boost = Reblog.create!(actor: user, object: create(:activity_pub_object, :note, actor: create(:actor, :remote)),
                             created_at: 25.minutes.ago)

      get "/api/v1/accounts/#{user.id}/statuses", params: { min_id: posts[0].id, limit: 2 }, headers: auth

      expect(response_ids).to eq([boost.timeline_id, posts[1].id])
      expect(link_params('prev')).to eq('min_id' => boost.timeline_id, 'limit' => '2')
      expect(link_params('next')).to eq('max_id' => posts[1].id, 'limit' => '2')
    end

    it 'does not return the boost given as min_id again' do
      boost = Reblog.create!(actor: user, object: create(:activity_pub_object, :note, actor: create(:actor, :remote)),
                             created_at: 5.minutes.ago)

      get "/api/v1/accounts/#{user.id}/statuses", params: { min_id: boost.timeline_id }, headers: auth

      expect(response_ids).to eq([])
    end

    it 'has no next link on the last page' do
      get "/api/v1/accounts/#{user.id}/statuses", params: { limit: 10 }, headers: auth

      expect(response_ids.size).to eq(4)
      expect(link_params('next')).to be_nil
      expect(link_params('prev')).to include('min_id' => posts[3].id)
    end
  end
end
