# frozen_string_literal: true

require 'rails_helper'

# v2の未読数は、一覧と同じグループの数で数える(Mastodonと同じ)。
# v2の clear・dismiss でも、v1と同じく既読位置(マーカー)が消えた通知を指したまま残らないようにする
RSpec.describe 'Grouped unread count and the read marker', type: :request do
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
  let(:other_status) { create(:activity_pub_object, actor: user) }

  def notify(type, status:)
    Notification.create!(account: user, from_account: create(:actor, :remote), notification_type: type,
                         activity_type: 'ActivityPubObject', activity_id: status.id.to_s)
  end

  def mark_read_up_to(notification)
    Marker.create!(actor: user, timeline: 'notifications', last_read_id: notification.id.to_s, version: 1)
  end

  def marker_id
    Marker.find_by(actor: user, timeline: 'notifications')&.last_read_id
  end

  def unread_count(version)
    get "/api/#{version}/notifications/unread_count", headers: auth
    response.parsed_body['count']
  end

  describe 'GET /api/v2/notifications/unread_count' do
    it 'counts the favourites of one post as one group' do
      3.times { notify('favourite', status: status) }
      notify('mention', status: other_status)

      expect(unread_count('v2')).to eq(2)
      expect(unread_count('v1')).to eq(4)
    end

    it 'counts a group that continues after the read marker once' do
      mark_read_up_to(notify('favourite', status: status))
      2.times { notify('favourite', status: status) }

      expect(unread_count('v2')).to eq(1)
    end
  end

  describe 'POST /api/v2/notifications/:group_key/dismiss' do
    it 'moves the read marker to the notification before the dismissed group' do
      older = notify('mention', status: other_status)
      favourite = notify('favourite', status: status)
      mark_read_up_to(favourite)

      post "/api/v2/notifications/favourite-#{status.id}-#{favourite.created_at.to_i / 3600}/dismiss", headers: auth

      expect(response).to have_http_status(:ok)
      expect(Notification.exists?(favourite.id)).to be(false)
      expect(marker_id).to eq(older.id.to_s)
    end
  end

  describe 'POST /api/v2/notifications/clear' do
    it 'removes the read marker together with the notifications' do
      mark_read_up_to(notify('mention', status: other_status))

      post '/api/v2/notifications/clear', headers: auth

      expect(user.notifications.count).to eq(0)
      expect(marker_id).to be_nil
    end
  end

  describe 'POST /api/v1/notifications/:id/dismiss' do
    it 'moves the read marker to the previous notification' do
      older = notify('mention', status: other_status)
      dismissed = notify('mention', status: status)
      mark_read_up_to(dismissed)

      post "/api/v1/notifications/#{dismissed.id}/dismiss", headers: auth

      expect(marker_id).to eq(older.id.to_s)
    end

    it 'keeps the read marker when another notification is dismissed' do
      marked = notify('mention', status: other_status)
      dismissed = notify('mention', status: status)
      mark_read_up_to(marked)

      post "/api/v1/notifications/#{dismissed.id}/dismiss", headers: auth

      expect(marker_id).to eq(marked.id.to_s)
    end
  end
end
