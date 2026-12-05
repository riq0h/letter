# frozen_string_literal: true

require 'rails_helper'

# 画像付きの予約投稿も作成・一覧・表示でき、公開した投稿は取得できるap_idになる
RSpec.describe 'Scheduled statuses with media', type: :request do
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback', confidential: false)
  end
  let(:token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: owner.id, application: application, scopes: 'read write',
                                    expires_in: 2.hours)
  end
  let(:auth) { { 'Authorization' => "Bearer #{token.token}" } }

  def upload(name)
    media = build(:media_attachment, actor: owner, object: nil, remote_url: nil, file_name: name)
    media.file.attach(io: StringIO.new('image'), filename: name, content_type: 'image/jpeg')
    media.save!
    media
  end

  it 'creates, lists and shows a scheduled status with its media in the given order' do
    first = upload('first.jpg')
    second = upload('second.jpg')

    post '/api/v1/statuses', params: { status: 'later', scheduled_at: 1.hour.from_now.iso8601,
                                       media_ids: [second.id.to_s, first.id.to_s] }, headers: auth

    expect(response).to have_http_status(:ok).or have_http_status(:created)
    created = response.parsed_body
    expect(created['media_attachments'].pluck('id')).to eq([second.id.to_s, first.id.to_s])

    get '/api/v1/scheduled_statuses', headers: auth
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.first['media_attachments'].size).to eq(2)

    get "/api/v1/scheduled_statuses/#{created['id']}", headers: auth
    expect(response).to have_http_status(:ok)
  end

  it 'publishes the status with an ap_id under the account, like other posts' do
    scheduled = owner.scheduled_statuses.create!(scheduled_at: 1.hour.from_now, params: { 'status' => 'later' },
                                                 media_attachment_ids: [])

    result = PublishScheduledStatusOrganizer.call(scheduled)

    status = result.status
    expect(status.ap_id).to end_with("/users/owner/posts/#{status.id}")
  end
end
