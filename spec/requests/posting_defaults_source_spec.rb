# frozen_string_literal: true

require 'rails_helper'

# 新しい投稿の既定値(公開範囲・閲覧注意・言語)は update_credentials の source で保存し、
# 自分のアカウントの source と、指定の無い投稿の作成で使う(Mastodonと同じ)
RSpec.describe 'Posting defaults', type: :request do
  let(:user) { create(:actor, username: 'owner', local: true) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback', confidential: false)
  end
  let(:token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application, scopes: 'read write',
                                    expires_in: 2.hours)
  end
  let(:auth) { { 'Authorization' => "Bearer #{token.token}" } }

  def source
    get '/api/v1/accounts/verify_credentials', headers: auth
    response.parsed_body['source']
  end

  describe 'PATCH /api/v1/accounts/update_credentials' do
    it 'saves the defaults given in source and returns them' do
      patch '/api/v1/accounts/update_credentials',
            params: { source: { privacy: 'unlisted', sensitive: 'true', language: 'en' } }, headers: auth

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body['source']).to include('privacy' => 'unlisted', 'sensitive' => true, 'language' => 'en')
      expect(source).to include('privacy' => 'unlisted', 'sensitive' => true, 'language' => 'en')
    end

    it 'does not take a direct message as the default visibility' do
      patch '/api/v1/accounts/update_credentials', params: { source: { privacy: 'direct' } }, headers: auth

      expect(source['privacy']).to eq('public')
    end
  end

  it 'returns the number of follow requests waiting for approval in source' do
    create(:follow, actor: create(:actor, :remote), target_actor: user, accepted: false)

    expect(source['follow_requests_count']).to eq(1)
  end

  describe 'POST /api/v1/statuses' do
    before do
      user.update!(settings: { 'posting:default:visibility' => 'unlisted', 'posting:default:sensitive' => true })
    end

    it 'uses the saved defaults when the client does not choose' do
      post '/api/v1/statuses', params: { status: 'hello' }, headers: auth

      expect(response.parsed_body).to include('visibility' => 'unlisted', 'sensitive' => true)
    end

    it 'keeps what the client chose' do
      post '/api/v1/statuses', params: { status: 'hello', visibility: 'public', sensitive: 'false' }, headers: auth

      expect(response.parsed_body).to include('visibility' => 'public', 'sensitive' => false)
    end

    it 'uses the default visibility for a scheduled post' do
      post '/api/v1/statuses', params: { status: 'later', scheduled_at: 1.hour.from_now.iso8601 }, headers: auth

      expect(response.parsed_body.dig('params', 'visibility')).to eq('unlisted')
    end
  end
end
