# frozen_string_literal: true

require 'rails_helper'

# 通知一覧(v1・v2)の min_id は、min_id の直後から limit 件(v2 は limit グループ)を新しい順で返す。
# Linkの prev は返した中で最も新しい通知の直後、next は最も古い通知の手前を指す
# (Mastodonの Paginable#to_a_paginated_by_id、Notification::Groups#to_a_grouped_paginated_by_id と同じ)
RSpec.describe 'Notification pages after min_id', type: :request do
  let(:user) { create(:actor, username: 'owner', local: true) }
  let(:auth) do
    application = Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback',
                                                  confidential: false)
    token = Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application, scopes: 'read',
                                            expires_in: 2.hours)
    { 'Authorization' => "Bearer #{token.token}" }
  end

  def link_params(rel)
    url = response.headers['Link'].to_s[/<([^>]+)>; rel="#{rel}"/, 1]
    url && Rack::Utils.parse_nested_query(URI(url).query)
  end

  def mention
    create(:notification, :mention_notification, account: user)
  end

  def favourite_of(status)
    create(:notification, :favourite_notification, account: user, activity_id: status.id.to_s)
  end

  describe 'GET /api/v1/notifications' do
    let!(:notifications) { Array.new(5) { create(:notification, :follow_notification, account: user) } }

    it 'returns the notifications right after min_id, newest first' do
      get '/api/v1/notifications', params: { min_id: notifications[0].id, limit: 2 }, headers: auth

      expect(response.parsed_body.pluck('id')).to eq([notifications[2].id.to_s, notifications[1].id.to_s])
      expect(link_params('prev')).to include('min_id' => notifications[2].id.to_s)
      expect(link_params('next')).to include('max_id' => notifications[1].id.to_s)
    end

    it 'links to the older notifications from a page after min_id that is not full' do
      get '/api/v1/notifications', params: { min_id: notifications[3].id, limit: 2 }, headers: auth

      expect(response.parsed_body.pluck('id')).to eq([notifications[4].id.to_s])
      expect(link_params('next')).to include('max_id' => notifications[4].id.to_s, 'limit' => '2')
      expect(link_params('prev')).to include('min_id' => notifications[4].id.to_s)
    end

    it 'still returns the newest notifications for since_id' do
      get '/api/v1/notifications', params: { since_id: notifications[0].id, limit: 2 }, headers: auth

      expect(response.parsed_body.pluck('id')).to eq([notifications[4].id.to_s, notifications[3].id.to_s])
    end

    it 'keeps the read marker in a page after min_id when the client does not ask for its type' do
      marked = create(:notification, :follow_request_notification, account: user)
      newer = mention
      user.markers.create!(timeline: 'notifications', last_read_id: marked.id.to_s)

      get '/api/v1/notifications',
          params: { min_id: notifications[3].id, limit: 3, types: %w[mention favourite reblog follow] }, headers: auth

      expect(response.parsed_body.pluck('id')).to eq([newer.id.to_s, marked.id.to_s, notifications[4].id.to_s])
    end

    it 'links to the newer notifications from the first page of v1 and v2' do
      get '/api/v1/notifications', params: { limit: 2 }, headers: auth
      expect(link_params('prev')).to include('min_id' => notifications[4].id.to_s)

      get '/api/v2/notifications', params: { limit: 2, grouped_types: ['favourite'] }, headers: auth
      expect(link_params('prev')).to include('min_id' => notifications[4].id.to_s)
    end
  end

  describe 'GET /api/v2/notifications' do
    let(:status) { create(:activity_pub_object, :note, actor: user, local: true) }
    let!(:mentions) { Array.new(5) { mention } }

    def group_ids
      response.parsed_body['notification_groups'].pluck('most_recent_notification_id')
    end

    it 'returns the groups right after min_id, newest first, and links to both neighbours' do
      get '/api/v2/notifications', params: { min_id: mentions[0].id, limit: 2 }, headers: auth

      expect(group_ids).to eq([mentions[2].id.to_s, mentions[1].id.to_s])
      expect(link_params('prev')).to include('min_id' => mentions[2].id.to_s, 'limit' => '2')
      expect(link_params('next')).to include('max_id' => mentions[1].id.to_s, 'limit' => '2')
    end

    it 'reaches every newer notification once by following prev' do
      seen = []
      params = { min_id: mentions[0].id, limit: 2 }
      3.times do
        get '/api/v2/notifications', params: params, headers: auth
        seen.concat(group_ids.reverse)
        params = link_params('prev')
      end

      expect(seen).to eq(mentions[1..].map { |notification| notification.id.to_s })
    end

    it 'still returns the newest groups for since_id' do
      get '/api/v2/notifications', params: { since_id: mentions[0].id, limit: 2 }, headers: auth

      expect(group_ids).to eq([mentions[4].id.to_s, mentions[3].id.to_s])
    end

    it 'counts in a group only the notifications up to the newer page, and the rest on that page' do
      first = favourite_of(status)
      middle = mention
      later = favourite_of(status)
      last = mention

      get '/api/v2/notifications', params: { min_id: mentions[4].id, limit: 2 }, headers: auth

      groups = response.parsed_body['notification_groups']
      expect(groups.pluck('most_recent_notification_id')).to eq([middle.id.to_s, first.id.to_s])
      expect(groups.last).to include('notifications_count' => 1, 'page_min_id' => first.id.to_s, 'page_max_id' => first.id.to_s)
      expect(link_params('prev')).to include('min_id' => middle.id.to_s)
      group_key = groups.last['group_key']

      get '/api/v2/notifications', params: link_params('prev'), headers: auth

      groups = response.parsed_body['notification_groups']
      expect(groups.pluck('most_recent_notification_id')).to eq([last.id.to_s, later.id.to_s])
      expect(groups.last).to include('group_key' => group_key, 'notifications_count' => 1)
    end

    it 'puts notifications of one group after min_id together' do
      older = favourite_of(status)
      newer = favourite_of(status)

      get '/api/v2/notifications', params: { min_id: mentions[4].id, limit: 2 }, headers: auth

      expect(response.parsed_body['notification_groups'].sole)
        .to include('notifications_count' => 2, 'most_recent_notification_id' => newer.id.to_s,
                    'page_min_id' => older.id.to_s, 'page_max_id' => newer.id.to_s)
      expect(link_params('prev')).to include('min_id' => newer.id.to_s)
      expect(link_params('next')).to include('max_id' => older.id.to_s)
    end
  end
end
