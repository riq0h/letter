# frozen_string_literal: true

require 'rails_helper'

# クライアントからのプロフィール編集(update_credentials)と、編集用の値(verify_credentials の source)
RSpec.describe 'Account credentials', type: :request do
  let(:user) { create(:actor) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Test App', redirect_uri: 'https://localhost', confidential: false)
  end
  let(:access_token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application,
                                    scopes: 'read write follow', expires_in: 2.hours)
  end
  let(:auth) { { 'Authorization' => "Bearer #{access_token.token}" } }

  def update_credentials(params)
    patch '/api/v1/accounts/update_credentials', params: params, headers: auth
  end

  describe 'locked and bot' do
    it 'makes follows need approval when locked is set' do
      update_credentials(locked: 'true')

      expect(response).to have_http_status(:ok)
      expect(user.reload.manually_approves_followers).to be(true)
      expect(response.parsed_body['locked']).to be(true)
    end

    it 'turns the account into a Service when bot is set, and back into a Person' do
      update_credentials(bot: 'true')

      expect(user.reload.actor_type).to eq('Service')
      expect(response.parsed_body['bot']).to be(true)

      update_credentials(bot: 'false')

      expect(user.reload.actor_type).to eq('Person')
      expect(response.parsed_body['bot']).to be(false)
    end

    it 'leaves both settings alone when the client does not send them' do
      user.update!(manually_approves_followers: true, actor_type: 'Service')

      update_credentials(display_name: 'New name')

      expect(user.reload.manually_approves_followers).to be(true)
      expect(user.actor_type).to eq('Service')
    end
  end

  describe 'unlocking' do
    let(:requesters) { create_list(:actor, 2, :remote) }

    before do
      user.update!(manually_approves_followers: true)
      requesters.each_with_index do |requester, index|
        follow = create(:follow, actor: requester, target_actor: user, accepted: false,
                                 follow_activity_ap_id: "https://remote.example.com/follows/#{index}")
        Notification.create_follow_request_notification(follow)
      end
    end

    it 'authorizes every pending follow request and sends Accept for each' do
      expect { update_credentials(locked: 'false') }.to have_enqueued_job(SendAcceptJob).twice

      expect(Follow.where(target_actor: user).pluck(:accepted)).to eq([true, true])
      expect(Notification.where(account: user, notification_type: 'follow_request')).to be_empty
    end

    it 'authorizes the other requests when one of them fails' do
      failing = Follow.where(target_actor: user).order(:id).first
      allow(Follow).to receive(:find_each).and_call_original
      allow_any_instance_of(Follow).to receive(:accept!).and_wrap_original do |original, *args|
        raise ActiveRecord::StatementInvalid, 'database is locked' if original.receiver.id == failing.id

        original.call(*args)
      end

      update_credentials(locked: 'false')

      expect(response).to have_http_status(:ok)
      expect(Follow.where(target_actor: user).order(:id).pluck(:accepted)).to eq([false, true])
    end

    it 'keeps the requests pending while the account stays locked' do
      expect { update_credentials(display_name: 'New name') }.not_to have_enqueued_job(SendAcceptJob)

      expect(Follow.where(target_actor: user).pluck(:accepted)).to eq([false, false])
    end
  end

  describe 'distributing the profile', :memory_cache do
    it 'sends an Update when only the profile fields change' do
      expect { update_credentials(fields_attributes: { '0' => { name: 'Site', value: 'https://site.example' } }) }
        .to have_enqueued_job(SendProfileUpdateJob).with(user.id)
    end

    it 'sends an Update when the bot setting changes' do
      expect { update_credentials(bot: 'true') }.to have_enqueued_job(SendProfileUpdateJob).with(user.id)
    end
  end

  describe 'state' do
    let(:usable) { { 'functional' => true, 'confirmed' => true, 'approved' => true, 'error_code' => nil, 'error' => nil } }

    it 'tells clients that the account is usable' do
      get '/api/v1/accounts/verify_credentials', headers: auth
      expect(response.parsed_body['state']).to eq(usable)

      update_credentials(display_name: 'Owner')
      expect(response.parsed_body['state']).to eq(usable)
    end

    it 'is not part of the account that others see' do
      get "/api/v1/accounts/#{user.id}", headers: auth

      expect(response.parsed_body).not_to have_key('state')
    end
  end

  describe 'source.fields' do
    before do
      user.update!(fields: [{ 'name' => 'Tom & Jerry', 'value' => 'https://shop.example/?a=1&b=2' },
                            { 'name' => 'Note', 'value' => 'I <3 cats' }].to_json)
    end

    it 'returns no fields instead of failing when the stored value is not a list' do
      user.update_column(:fields, { 'name' => 'Site' }.to_json)

      get '/api/v1/accounts/verify_credentials', headers: auth

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.dig('source', 'fields')).to eq([])
    end

    it 'returns the stored values as they are, for clients to put in the edit form' do
      get '/api/v1/accounts/verify_credentials', headers: auth

      expect(response.parsed_body.dig('source', 'fields')).to eq(
        [{ 'name' => 'Tom & Jerry', 'value' => 'https://shop.example/?a=1&b=2', 'verified_at' => nil },
         { 'name' => 'Note', 'value' => 'I <3 cats', 'verified_at' => nil }]
      )
    end

    it 'keeps the displayed fields as HTML' do
      get '/api/v1/accounts/verify_credentials', headers: auth

      expect(response.parsed_body['fields'].first['value']).to include('<a ')
    end

    it 'saves the values unchanged when a client sends source.fields back' do
      get '/api/v1/accounts/verify_credentials', headers: auth
      fields = response.parsed_body.dig('source', 'fields')

      update_credentials(fields_attributes: fields.each_with_index.to_h do |field, index|
        [index.to_s, field.slice('name', 'value')]
      end)

      expect(JSON.parse(user.reload.fields)).to eq(
        [{ 'name' => 'Tom & Jerry', 'value' => 'https://shop.example/?a=1&b=2' },
         { 'name' => 'Note', 'value' => 'I <3 cats' }]
      )
    end
  end
end
