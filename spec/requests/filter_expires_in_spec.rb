# frozen_string_literal: true

require 'rails_helper'

# フィルタの期限は、Mastodonと同じく今からの秒数(expires_in)で受け取る。一覧は期限の過ぎたものも返す
RSpec.describe 'Expiry of filters', type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let(:user) { create(:actor, username: 'owner', local: true) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback', confidential: false)
  end
  let(:token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application, scopes: 'read write',
                                    expires_in: 2.hours)
  end
  let(:auth) { { 'Authorization' => "Bearer #{token.token}" } }

  it 'sets the end from expires_in and clears it with an empty value' do
    freeze_time do
      post '/api/v2/filters', params: { title: 'Spoilers', context: ['home'], expires_in: 86_400 }, headers: auth

      expect(response).to have_http_status(:ok)
      filter = user.filters.last
      expect(filter.expires_at).to eq(1.day.from_now)
      expect(Time.zone.parse(response.parsed_body['expires_at'])).to eq(1.day.from_now)

      put "/api/v2/filters/#{filter.id}", params: { expires_in: '' }, headers: auth

      expect(filter.reload.expires_at).to be_nil
    end
  end

  it 'keeps the end when expires_in is not sent' do
    filter = Filter.create!(actor: user, title: 'Spoilers', context: %w[home], filter_action: 'warn', expires_at: 1.day.from_now)

    put "/api/v2/filters/#{filter.id}", params: { title: 'Plot' }, headers: auth

    expect(filter.reload).to have_attributes(title: 'Plot', expires_at: be_within(1.second).of(1.day.from_now))
  end

  it 'lists expired filters too' do
    Filter.create!(actor: user, title: 'Old', context: %w[home], filter_action: 'warn', expires_at: 1.day.ago)
    Filter.create!(actor: user, title: 'Current', context: %w[home], filter_action: 'warn')

    get '/api/v2/filters', headers: auth

    expect(response.parsed_body.pluck('title')).to contain_exactly('Old', 'Current')
  end
end
