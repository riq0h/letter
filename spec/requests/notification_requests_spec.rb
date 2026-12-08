# frozen_string_literal: true

require 'rails_helper'

# 方針で絞り込んだ通知(filtered)は、通知の一覧・未読数・ストリーミング・プッシュ通知に出さず、メンションと引用を
# 送り主ごとのリクエストにまとめる。リクエストを受け入れると通知の一覧に入り、消すと通知ごと消える(Mastodon 4.3以降)
RSpec.describe 'Filtered notifications and notification requests', type: :request do
  include ActiveJob::TestHelper

  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:stranger) { create(:actor, :remote, username: 'stranger') }
  let(:friend) { create(:actor, :remote, username: 'friend') }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback', confidential: false)
  end
  let(:token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: owner.id, application: application, scopes: 'read write follow',
                                    expires_in: 2.hours)
  end
  let(:auth) { { 'Authorization' => "Bearer #{token.token}" } }

  before { create(:follow, :accepted, actor: owner, target_actor: friend) }

  def save_policy(values)
    put '/api/v2/notifications/policy', params: values, headers: auth
    expect(response).to have_http_status(:ok)
  end

  # sender の投稿が所有者をメンションする(受け取ったときと同じく、メンションの記録が通知を作る)
  def mention_from(sender, **attributes)
    status = create(:activity_pub_object, :remote, actor: sender, **attributes)
    Mention.create!(object: status, actor: owner, ap_id: "#{status.ap_id}#mention-#{owner.id}")
    status
  end

  # sender から所有者へのDMが届く(取り込みでメンションの通知と会話を作る)
  def direct_message_from(sender)
    data = { 'id' => "#{sender.ap_id}/notes/#{SecureRandom.hex(8)}", 'type' => 'Note', 'attributedTo' => sender.ap_id,
             'content' => '<p>hello</p>', 'published' => Time.current.iso8601, 'to' => [owner.ap_id],
             'tag' => [{ 'type' => 'Mention', 'href' => owner.ap_id }] }
    RemoteStatusImporter.new(data, sender, pushed: true).import!
  end

  def conversation_last_status_ids
    get '/api/v1/conversations', headers: auth
    expect(response).to have_http_status(:ok)
    response.parsed_body.map { |conversation| conversation.dig('last_status', 'id') }
  end

  def listed(params = {})
    get '/api/v1/notifications', params: params, headers: auth
    response.parsed_body
  end

  def grouped
    get '/api/v2/notifications', headers: auth
    response.parsed_body['notification_groups']
  end

  def unread_count(version)
    get "/api/#{version}/notifications/unread_count", headers: auth
    response.parsed_body['count']
  end

  def requests
    get '/api/v1/notifications/requests', headers: auth
    expect(response).to have_http_status(:ok)
    response.parsed_body
  end

  def summary(version = 'v2')
    get "/api/#{version}/notifications/policy", headers: auth
    response.parsed_body['summary']
  end

  context 'when notifications from accounts the owner does not follow are filtered' do
    before { save_policy(for_not_following: 'filter') }

    it 'keeps a filtered mention out of the lists and the unread counts' do
      accepted = mention_from(friend)
      filtered = mention_from(stranger)

      expect(listed.pluck('status').pluck('id')).to eq([accepted.id.to_s])
      expect(grouped.pluck('status_id')).to eq([accepted.id.to_s])
      expect(unread_count('v1')).to eq(1)
      expect(unread_count('v2')).to eq(1)

      with_filtered = listed(include_filtered: true)
      expect(with_filtered.pluck('status').pluck('id')).to eq([filtered.id.to_s, accepted.id.to_s])
      expect(with_filtered.pluck('filtered')).to eq([true, nil])
    end

    it 'does not stream or push a filtered notification' do
      allow(Streaming::Listeners).to receive_messages(listening?: true, timelines_listening?: true)
      create(:web_push_subscription, :with_alerts, actor: owner)

      expect { mention_from(stranger) }.not_to have_enqueued_job(SendWebPushNotificationJob)
      expect(StreamingEvent.where(kind: 'notification')).to be_empty

      expect { mention_from(friend) }.to have_enqueued_job(SendWebPushNotificationJob)
      expect(StreamingEvent.where(kind: 'notification', recipient_id: owner.id).count).to eq(1)
    end

    it 'gathers the filtered mentions of each sender into a request' do
      mention_from(stranger)
      latest = mention_from(stranger)
      mention_from(create(:actor, :remote))

      request = requests.find { |entry| entry['account']['id'] == stranger.id.to_s }
      expect(requests.size).to eq(2)
      expect(request).to include('notifications_count' => '2', 'id' => be_a(String), 'created_at' => be_present,
                                 'updated_at' => be_present)
      expect(request['last_status']['id']).to eq(latest.id.to_s)
      expect(summary('v1')).to eq('pending_requests_count' => 2, 'pending_notifications_count' => 3)
      expect(summary('v2')).to eq('pending_requests_count' => 2, 'pending_notifications_count' => 3)

      get "/api/v1/notifications/requests/#{request['id']}", headers: auth
      expect(response.parsed_body).to include('id' => request['id'], 'notifications_count' => '2')
    end

    # PhanpyとMoshidonは、リクエストの中身を「その相手からの通知」(account_id)で読む
    it 'lists the filtered notifications of a sender when that sender is asked for' do
      status = mention_from(stranger)

      from_sender = listed(account_id: stranger.id)

      expect(from_sender.size).to eq(1)
      expect(from_sender.first).to include('type' => 'mention', 'filtered' => true)
      expect(from_sender.first['status']['id']).to eq(status.id.to_s)
    end

    it 'filters a favourite too, without making a request for it' do
      Favourite.create!(actor: stranger, object: create(:activity_pub_object, actor: owner))

      expect(Notification.where(account: owner, from_account: stranger).pluck(:notification_type, :filtered))
        .to eq([['favourite', true]])
      expect(listed).to be_empty
      expect(requests).to be_empty
    end

    it 'moves the notifications of an accepted request into the list and stops filtering the sender' do
      first = mention_from(stranger)
      Favourite.create!(actor: stranger, object: create(:activity_pub_object, actor: owner))

      post "/api/v1/notifications/requests/#{requests.first['id']}/accept", headers: auth

      expect(response).to have_http_status(:ok)
      expect(listed.pluck('type')).to contain_exactly('mention', 'favourite')
      expect(listed.pluck('filtered').compact).to be_empty
      expect(requests).to be_empty
      expect(summary).to eq('pending_requests_count' => 0, 'pending_notifications_count' => 0)

      later = mention_from(stranger)
      expect(listed(types: ['mention']).pluck('status').pluck('id')).to eq([later.id.to_s, first.id.to_s])

      get '/api/v1/notifications/requests/merged', headers: auth
      expect(response.parsed_body).to eq('merged' => true)
    end

    it 'deletes the filtered notifications of a dismissed request and keeps filtering the sender' do
      mention_from(stranger)
      kept = mention_from(friend)

      post "/api/v1/notifications/requests/#{requests.first['id']}/dismiss", headers: auth

      expect(response).to have_http_status(:ok)
      expect(Notification.where(account: owner).pluck(:activity_id)).to eq([kept.id.to_s])
      expect(requests).to be_empty

      mention_from(stranger)
      expect(listed.size).to eq(1)
      expect(requests.size).to eq(1)
    end

    # Moshidonは既読位置の通知を一覧の中から探すので、一覧に出ない絞り込まれた通知を既読位置にしない
    it 'moves the read marker past filtered notifications when the marked notification goes away' do
      mention_from(friend)
      mention_from(stranger)
      mention_from(friend)
      oldest, _filtered, newest = Notification.where(account: owner).order(:id).to_a
      Marker.create!(actor: owner, timeline: 'notifications', last_read_id: newest.id.to_s, version: 1)

      post "/api/v1/notifications/#{newest.id}/dismiss", headers: auth

      expect(response).to have_http_status(:ok)
      expect(owner.markers.for_timeline('notifications').first.last_read_id).to eq(oldest.id.to_s)

      again = mention_from(friend)
      newer = Notification.find_by!(account: owner, activity_id: again.id.to_s)
      owner.markers.for_timeline('notifications').first.update!(last_read_id: newer.id.to_s)
      again.destroy!

      expect(owner.markers.for_timeline('notifications').first.last_read_id).to eq(oldest.id.to_s)
      expect(listed.pluck('id')).to eq([oldest.id.to_s])
    end

    it 'keeps a filtered direct message out of the conversations until its request is accepted' do
      direct = direct_message_from(stranger)
      expect(conversation_last_status_ids).to be_empty

      post "/api/v1/notifications/requests/#{requests.first['id']}/accept", headers: auth

      expect(response).to have_http_status(:ok)
      expect(conversation_last_status_ids).to eq([direct.id.to_s])

      later = direct_message_from(stranger)
      expect(conversation_last_status_ids).to eq([later.id.to_s])
    end

    it 'accepts and dismisses several requests at once' do
      others = Array.new(2) { create(:actor, :remote) }
      [stranger, *others].each { |sender| mention_from(sender) }
      ids = requests.to_h { |entry| [entry['account']['id'], entry['id']] }

      post '/api/v1/notifications/requests/accept', params: { id: [ids[stranger.id.to_s], ids[others.first.id.to_s]] },
                                                    headers: auth
      expect(response).to have_http_status(:ok)
      expect(listed.pluck('account').pluck('id')).to contain_exactly(stranger.id.to_s, others.first.id.to_s)

      post '/api/v1/notifications/requests/dismiss', params: { id: [ids[others.last.id.to_s]] }, headers: auth
      expect(response).to have_http_status(:ok)
      expect(requests).to be_empty
      expect(Notification.where(from_account: others.last)).to be_empty
    end

    it 'counts a request again when a filtered mention is deleted, and removes it with the last one' do
      first = mention_from(stranger)
      second = mention_from(stranger)

      second.destroy!
      expect(requests.pluck('notifications_count')).to eq(['1'])

      first.destroy!
      expect(requests).to be_empty
    end

    it 'removes the request of an account that gets blocked' do
      mention_from(stranger)

      post "/api/v1/accounts/#{stranger.id}/block", headers: auth

      expect(requests).to be_empty
      expect(summary).to eq('pending_requests_count' => 0, 'pending_notifications_count' => 0)
    end

    it 'removes the request and the acceptance of a sender whose account is deleted' do
      mention_from(stranger)
      accepted = create(:actor, :remote)
      mention_from(accepted)
      post "/api/v1/notifications/requests/#{NotificationRequest.find_by!(from_account: accepted).id}/accept", headers: auth

      job = DeleteRemoteActorJob.new
      allow(job).to receive(:sleep)
      [stranger, accepted].each { |account| job.perform(account.id) }

      expect(Actor.where(id: [stranger.id, accepted.id])).to be_empty
      expect(requests).to be_empty
    end

    it 'removes the requests of the accounts on a domain that gets blocked' do
      mention_from(stranger)

      post '/api/v1/domain_blocks', params: { domain: stranger.domain }, headers: auth

      expect(requests).to be_empty
    end

    it 'removes the requests when the notifications are cleared' do
      mention_from(stranger)

      post '/api/v1/notifications/clear', headers: auth

      expect(requests).to be_empty
    end

    it 'does not show or accept the request of another account' do
      mention_from(stranger)
      request = NotificationRequest.find_by!(account: owner)
      other = create(:actor, username: 'other', local: true)
      other_token = Doorkeeper::AccessToken.create!(resource_owner_id: other.id, application: application,
                                                    scopes: 'read write', expires_in: 2.hours)
      other_auth = { 'Authorization' => "Bearer #{other_token.token}" }

      get "/api/v1/notifications/requests/#{request.id}", headers: other_auth
      expect(response).to have_http_status(:not_found)

      post "/api/v1/notifications/requests/#{request.id}/accept", headers: other_auth
      expect(response).to have_http_status(:not_found)
      expect(NotificationRequest.exists?(request.id)).to be(true)
    end
  end

  context 'when notifications from accounts the owner does not follow are dropped' do
    before { save_policy(for_not_following: 'drop') }

    it 'makes no notification and no request' do
      mention_from(stranger)
      accepted = mention_from(friend)

      expect(Notification.where(account: owner).pluck(:activity_id)).to eq([accepted.id.to_s])
      expect(requests).to be_empty
    end

    it 'keeps a dropped direct message out of the conversations' do
      direct_message_from(stranger)
      accepted = direct_message_from(friend)

      expect(conversation_last_status_ids).to eq([accepted.id.to_s])
    end
  end
end
