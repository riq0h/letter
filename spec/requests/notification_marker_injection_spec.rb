# frozen_string_literal: true

require 'rails_helper'

# 既読位置(マーカー)の通知が一覧から外れたときの差し込みは、すべての種類を求める一覧に限る
RSpec.describe 'Marker notification in the notification list', type: :request do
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
  let!(:older) { create(:notification, account: user, from_account: friend, notification_type: 'mention') }
  let!(:marker_notification) { create(:notification, account: user, notification_type: 'quote') }
  let!(:newer) { create(:notification, account: user, from_account: friend, notification_type: 'mention') }

  before do
    Marker.create!(actor: user, timeline: 'notifications', last_read_id: marker_notification.id.to_s, version: 1)
  end

  def listed_ids(params)
    get '/api/v1/notifications', params: params, headers: auth
    response.parsed_body.pluck('id')
  end

  it 'adds the marker notification to a list of every type the client knows' do
    ids = listed_ids(types: %w[mention status reblog follow follow_request favourite poll update])

    expect(ids).to eq([newer.id.to_s, marker_notification.id.to_s, older.id.to_s])
  end

  it 'does not add it to a list of mentions only' do
    expect(listed_ids(types: %w[mention])).to eq([newer.id.to_s, older.id.to_s])
  end

  it 'does not add it when the client excludes its type' do
    expect(listed_ids(exclude_types: %w[quote favourite])).to eq([newer.id.to_s, older.id.to_s])
  end

  it 'does not add it to a list narrowed to one account' do
    ids = listed_ids(account_id: friend.id, types: %w[mention status reblog follow favourite])

    expect(ids).to eq([newer.id.to_s, older.id.to_s])
  end
end
