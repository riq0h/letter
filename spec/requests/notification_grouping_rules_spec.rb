# frozen_string_literal: true

require 'rails_helper'

# GET /api/v2/notifications のグループは、Mastodonの Notification::Groups と同じ規則で作る:
# お気に入り・ブースト(同じ投稿ごと)とフォローだけを、最初の通知から24時間(Mastodonの2倍)までまとめる
RSpec.describe 'Grouped notifications', type: :request do
  let(:user) { create(:actor, username: 'owner', local: true) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback', confidential: false)
  end
  let(:token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application, scopes: 'read write',
                                    expires_in: 2.hours)
  end
  let(:auth) { { 'Authorization' => "Bearer #{token.token}" } }
  let(:status) { create(:activity_pub_object, actor: user) }
  let(:start) { Time.zone.parse('2026-12-01 09:30') }

  def notify(type, at:, from: create(:actor, :remote), status: nil)
    attributes = if status
                   { activity_type: 'ActivityPubObject', activity_id: status.id.to_s }
                 else
                   { activity_type: 'Follow', activity_id: create(:follow, actor: from, target_actor: user).id.to_s }
                 end
    Notification.create!(account: user, from_account: from, notification_type: type, **attributes)
                .tap { |notification| notification.update_column(:created_at, at) }
  end

  def groups(params = {})
    get '/api/v2/notifications', params: params, headers: auth
    response.parsed_body['notification_groups']
  end

  it 'groups the favourites of a post within 24 hours of the first one' do
    notify('favourite', at: start, status: status)
    notify('favourite', at: start + 20.hours, status: status)
    notify('favourite', at: start + 30.hours, status: status)

    favourite_groups = groups.select { |group| group['type'] == 'favourite' }

    expect(favourite_groups.pluck('notifications_count')).to eq([1, 2])
    expect(favourite_groups.last['group_key']).to eq("favourite-#{status.id}-#{start.to_i / 3600}")
  end

  it 'groups follows and keeps every other kind apart' do
    notify('follow', at: start)
    notify('follow', at: start + 1.hour)
    notify('update', at: start + 2.hours, status: status)
    notify('update', at: start + 3.hours, status: status)

    result = groups

    expect(result.map { |group| [group['type'], group['notifications_count']] })
      .to eq([['update', 1], ['update', 1], ['follow', 2]])
    expect(result.first['group_key']).to start_with('ungrouped-')
  end

  it 'groups only the kinds in grouped_types' do
    notify('favourite', at: start, status: status)
    notify('favourite', at: start + 1.hour, status: status)

    result = groups(grouped_types: ['reblog'])

    expect(result.pluck('notifications_count')).to eq([1, 1])
  end

  it 'shows, lists the accounts of, and dismisses a group by its key' do
    first = notify('favourite', at: start, status: status)
    second = notify('favourite', at: start + 1.hour, status: status)
    key = groups.first['group_key']

    get "/api/v2/notifications/#{key}", headers: auth
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body['notification_groups'].first).to include('group_key' => key, 'notifications_count' => 2)
    expect(response.parsed_body['accounts'].pluck('id')).to contain_exactly(first.from_account_id.to_s, second.from_account_id.to_s)

    get "/api/v2/notifications/#{key}/accounts", headers: auth
    expect(response.parsed_body.pluck('id')).to eq([second.from_account_id.to_s, first.from_account_id.to_s])

    post "/api/v2/notifications/#{key}/dismiss", headers: auth
    expect(user.notifications.count).to eq(0)
  end

  it 'answers 404 for a key that matches nothing' do
    get '/api/v2/notifications/favourite-1-1', headers: auth

    expect(response).to have_http_status(:not_found)
  end
end
