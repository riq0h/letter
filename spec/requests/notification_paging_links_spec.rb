# frozen_string_literal: true

require 'rails_helper'

# 通知一覧の次・前のページ(Linkヘッダ)は絞り込みを引き継ぎ、v2のグループは最新の通知の時刻で表す
RSpec.describe 'Notification paging links', type: :request do
  let(:user) { create(:actor) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Test App', redirect_uri: 'https://localhost', confidential: false)
  end
  let(:access_token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application,
                                    scopes: 'read', expires_in: 2.hours)
  end
  let(:auth) { { 'Authorization' => "Bearer #{access_token.token}" } }
  let(:friend) { create(:actor, :remote) }

  def next_link_params
    url = response.headers['Link'].to_s[/<([^>]+)>; rel="next"/, 1]
    url && Rack::Utils.parse_nested_query(URI(url).query)
  end

  def favourite_of(status, from: friend, at: Time.current)
    create(:notification, :favourite_notification, account: user, from_account: from, activity_id: status.id.to_s)
      .tap { |notification| notification.update_column(:created_at, at) }
  end

  describe 'GET /api/v1/notifications' do
    before { create_list(:notification, 3, account: user, from_account: friend, notification_type: 'mention') }

    it 'keeps the types, the account and the limit in the next page link' do
      get '/api/v1/notifications', params: { types: ['mention'], account_id: friend.id, limit: 2 }, headers: auth

      expect(next_link_params).to include('types' => ['mention'], 'account_id' => friend.id.to_s, 'limit' => '2')
      expect(next_link_params['max_id']).to be_present
    end

    it 'keeps excluded types given as one value' do
      get '/api/v1/notifications', params: { exclude_types: 'follow', limit: 2 }, headers: auth

      expect(response).to have_http_status(:ok)
      expect(next_link_params).to include('exclude_types' => ['follow'])
    end
  end

  describe 'GET /api/v2/notifications' do
    let(:status) { create(:activity_pub_object, :note, actor: user, local: true) }
    let(:other_status) { create(:activity_pub_object, :note, actor: user, local: true) }

    it 'shows a group with the time and ids of its newest and oldest notifications' do
      older = favourite_of(status, from: create(:actor, :remote), at: 2.hours.ago)
      newer = favourite_of(status, at: 1.hour.ago)

      get '/api/v2/notifications', headers: auth

      group = response.parsed_body['notification_groups'].first
      expect(group).to include('notifications_count' => 2, 'most_recent_notification_id' => newer.id.to_s,
                               'page_max_id' => newer.id.to_s, 'page_min_id' => older.id.to_s)
      expect(Time.zone.parse(group['latest_page_notification_at'])).to be_within(1.second).of(newer.created_at)
    end

    it 'links to the next page when all the notifications it read fell into few groups' do
      read = Array.new(6) { |i| favourite_of(status, from: create(:actor, :remote), at: (10 - i).minutes.ago) }

      get '/api/v2/notifications', params: { limit: 1, types: %w[favourite], grouped_types: %w[favourite] }, headers: auth

      expect(response.parsed_body['notification_groups'].size).to eq(1)
      expect(next_link_params).to include('max_id' => read[1].id.to_s, 'types' => ['favourite'],
                                          'grouped_types' => ['favourite'], 'limit' => '1')
    end

    it 'answers a request for zero groups instead of failing' do
      favourite_of(status)

      get '/api/v2/notifications', params: { limit: 0 }, headers: auth

      expect(response).to have_http_status(:ok)
    end

    it 'counts only the notifications up to the next page when it cuts groups off' do
      favourite_of(status, at: 3.minutes.ago)
      favourite_of(other_status, at: 2.minutes.ago)
      newest = favourite_of(status, from: create(:actor, :remote), at: 1.minute.ago)

      get '/api/v2/notifications', params: { limit: 1 }, headers: auth

      group = response.parsed_body['notification_groups'].first
      expect(group).to include('most_recent_notification_id' => newest.id.to_s, 'notifications_count' => 1)
      expect(next_link_params['max_id']).to eq(newest.id.to_s)
    end
  end
end
