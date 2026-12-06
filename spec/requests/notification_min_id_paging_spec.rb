# frozen_string_literal: true

require 'rails_helper'

# 通知一覧の min_id は、min_id の直後から limit 件を返し、新しい側(prev)のLinkは返したものがあればいつも付ける
# (Mastodonの Paginable#to_a_paginated_by_id と Api::V1::NotificationsController と同じ)
RSpec.describe 'Notification pages after min_id', type: :request do
  let(:user) { create(:actor, username: 'owner', local: true) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback', confidential: false)
  end
  let(:token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application, scopes: 'read',
                                    expires_in: 2.hours)
  end
  let(:auth) { { 'Authorization' => "Bearer #{token.token}" } }
  let!(:notifications) { Array.new(5) { create(:notification, :follow_notification, account: user) } }

  def link_params(rel)
    url = response.headers['Link'].to_s[/<([^>]+)>; rel="#{rel}"/, 1]
    url && Rack::Utils.parse_nested_query(URI(url).query)
  end

  it 'returns the notifications right after min_id, newest first' do
    get '/api/v1/notifications', params: { min_id: notifications[0].id, limit: 2 }, headers: auth

    expect(response.parsed_body.pluck('id')).to eq([notifications[2].id.to_s, notifications[1].id.to_s])
    expect(link_params('prev')).to include('min_id' => notifications[2].id.to_s)
  end

  it 'links to the newer notifications from the first page of v1 and v2' do
    get '/api/v1/notifications', params: { limit: 2 }, headers: auth
    expect(link_params('prev')).to include('min_id' => notifications[4].id.to_s)

    get '/api/v2/notifications', params: { limit: 2, grouped_types: ['favourite'] }, headers: auth
    expect(link_params('prev')).to include('min_id' => notifications[4].id.to_s)
  end
end
