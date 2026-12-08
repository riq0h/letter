# frozen_string_literal: true

require 'rails_helper'

# 通知の受け取りの方針(Mastodon 4.3以降)。v1 は絞り込むかの真偽値、v2 は accept・filter・drop で、同じ方針を読み書きする
RSpec.describe 'Notification policy', type: :request do
  let(:user) { create(:actor) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://localhost', confidential: false)
  end
  let(:access_token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application, scopes: 'read write')
  end
  let(:auth) { { 'Authorization' => "Bearer #{access_token.token}" } }
  let(:summary) { { 'pending_requests_count' => 0, 'pending_notifications_count' => 0 } }

  def put_json(path, body)
    put path, params: body.to_json, headers: auth.merge('Content-Type' => 'application/json')
  end

  def policy(version)
    get "/api/#{version}/notifications/policy", headers: auth
    response.parsed_body
  end

  it 'reports through v1 that no notifications are filtered by default' do
    get '/api/v1/notifications/policy', headers: auth

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to eq(
      'filter_not_following' => false, 'filter_not_followers' => false, 'filter_new_accounts' => false,
      'filter_private_mentions' => false, 'filter_bots' => false, 'summary' => summary
    )
  end

  it 'reports through v2 that every notification is accepted by default' do
    get '/api/v2/notifications/policy', headers: auth

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to eq(
      'for_not_following' => 'accept', 'for_not_followers' => 'accept', 'for_new_accounts' => 'accept',
      'for_private_mentions' => 'accept', 'for_limited_accounts' => 'accept', 'for_bots' => 'accept', 'summary' => summary
    )
  end

  # Moshidonの「通知を絞り込む」は、4つのチェックをいつもまとめて、JSONの本文で v1 に送る
  it 'keeps the four checkboxes saved through v1 as a JSON body' do
    put_json '/api/v1/notifications/policy',
             filter_not_following: true, filter_not_followers: false, filter_new_accounts: true,
             filter_private_mentions: false, summary: nil

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include('filter_not_following' => true, 'filter_not_followers' => false,
                                            'filter_new_accounts' => true, 'filter_private_mentions' => false)
    expect(policy('v1')).to include('filter_not_following' => true, 'filter_new_accounts' => true,
                                    'filter_not_followers' => false)
    expect(policy('v2')).to include('for_not_following' => 'filter', 'for_new_accounts' => 'filter',
                                    'for_not_followers' => 'accept', 'for_private_mentions' => 'accept')
  end

  it 'unchecks a checkbox saved earlier' do
    put_json '/api/v1/notifications/policy', filter_not_following: true
    put_json '/api/v1/notifications/policy', filter_not_following: false

    expect(policy('v1')).to include('filter_not_following' => false)
  end

  it 'saves accept, filter and drop through v2 and leaves what was not sent' do
    put_json '/api/v2/notifications/policy', for_not_following: 'filter', for_bots: 'drop'
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include('for_not_following' => 'filter', 'for_bots' => 'drop')

    patch '/api/v2/notifications/policy', params: { for_new_accounts: 'drop' }, headers: auth

    expect(policy('v2')).to include('for_not_following' => 'filter', 'for_bots' => 'drop', 'for_new_accounts' => 'drop',
                                    'for_not_followers' => 'accept', 'for_limited_accounts' => 'accept')
  end

  it 'reports a kind that is dropped as filtered through v1' do
    put_json '/api/v2/notifications/policy', for_new_accounts: 'drop'

    expect(policy('v1')).to include('filter_new_accounts' => true, 'filter_not_following' => false)
  end

  it 'refuses a value other than accept, filter and drop' do
    put_json '/api/v2/notifications/policy', for_not_following: 'filter'

    put_json '/api/v2/notifications/policy', for_not_following: 'sometimes'

    expect(response).to have_http_status(:unprocessable_content)
    expect(policy('v2')).to include('for_not_following' => 'filter')
  end

  it 'keeps a policy for each account' do
    put_json '/api/v2/notifications/policy', for_not_following: 'drop'

    expect(NotificationPolicy.of(create(:actor)).for_not_following).to eq('accept')
  end

  it 'requires a token' do
    get '/api/v1/notifications/policy'

    expect(response).to have_http_status(:unauthorized)
  end
end
