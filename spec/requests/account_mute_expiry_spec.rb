# frozen_string_literal: true

require 'rails_helper'

# アカウントのミュートの期限(duration)。期限を過ぎたミュートは効かず、消される(Mastodonと同じ)
RSpec.describe 'Expiring account mutes' do # rubocop:disable RSpec/DescribeClass
  include ActiveSupport::Testing::TimeHelpers
  include ActiveJob::TestHelper

  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:remote) { create(:actor, :remote) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback', confidential: false)
  end
  let(:token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: owner.id, application: application, scopes: 'read write follow',
                                    expires_in: 1.day)
  end
  let(:auth) { { 'Authorization' => "Bearer #{token.token}" } }

  def mute(params = {})
    post "/api/v1/accounts/#{remote.id}/mute", params: params, headers: auth
    owner.mutes.find_by(target_actor: remote)
  end

  def notify
    Notification.safe_create!(account: owner, from_account: remote, notification_type: 'mention',
                              activity_type: 'ActivityPubObject', activity_id: create(:activity_pub_object).id.to_s)
  end

  it 'saves the end of the mute and schedules its removal' do
    freeze_time do
      record = nil
      expect { record = mute(duration: 3600) }.to have_enqueued_job(DeleteExpiredMutesJob).at(1.hour.from_now + 1.second)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body['muting']).to be(true)
      expect(record.expires_at).to eq(1.hour.from_now)
    end
  end

  it 'mutes without an end when duration is omitted or 0' do
    expect { mute }.not_to have_enqueued_job(DeleteExpiredMutesJob)
    expect(owner.mutes.find_by(target_actor: remote).expires_at).to be_nil

    expect(mute(duration: 0).expires_at).to be_nil
  end

  it 'turns a mute with an end into one without an end' do
    mute(duration: 3600)

    expect(mute.expires_at).to be_nil
  end

  it 'returns the end of the mute in the list of muted accounts' do
    freeze_time do
      mute(duration: 3600)

      get '/api/v1/mutes', headers: auth

      expect(response.parsed_body.pluck('id', 'mute_expires_at')).to eq([[remote.id.to_s, 1.hour.from_now.iso8601]])
    end
  end

  it 'returns null as the end of a mute without an end' do
    mute

    get '/api/v1/mutes', headers: auth

    expect(response.parsed_body.first).to include('id' => remote.id.to_s, 'mute_expires_at' => nil)
  end

  describe 'after the end of the mute' do
    before do
      mute(duration: 3600)
      travel 2.hours
    end

    it 'no longer reports the account as muted' do
      get '/api/v1/accounts/relationships', params: { id: [remote.id] }, headers: auth
      expect(response.parsed_body.first).to include('muting' => false, 'muting_notifications' => false)

      get '/api/v1/mutes', headers: auth
      expect(response.parsed_body).to eq([])
      expect(owner.muting?(remote)).to be(false)
      expect(owner.muted_actors).to be_empty
    end

    it 'notifies about the account again' do
      expect(notify).to be_present
    end

    it 'lists the account again among those who favourited a post' do
      status = create(:activity_pub_object, actor: owner)
      create(:favourite, actor: remote, object: status)

      get "/api/v1/statuses/#{status.id}/favourited_by", headers: auth

      expect(response.parsed_body.pluck('id')).to eq([remote.id.to_s])
    end

    it 'removes the mute' do
      DeleteExpiredMutesJob.perform_now

      expect(owner.mutes.count).to eq(0)
    end

    it 'can mute the account again' do
      expect(mute(duration: 600).expires_at).to be_within(1.second).of(10.minutes.from_now)
      expect(owner.mutes.count).to eq(1)
      expect(owner.muting?(remote)).to be(true)
    end
  end

  describe 'before the end of the mute' do
    before { mute(duration: 3600) }

    it 'reports the account as muted and drops its notifications' do
      travel 30.minutes

      expect(owner.muting?(remote)).to be(true)
      expect(owner.muted_actors).to eq([remote])
      expect(notify).to be_nil
    end

    it 'keeps the mute when the removal runs' do
      DeleteExpiredMutesJob.perform_now

      expect(owner.mutes.count).to eq(1)
    end

    it 'keeps a mute that was extended after the removal was scheduled' do
      mute(duration: 7200)
      travel 90.minutes

      DeleteExpiredMutesJob.perform_now

      expect(owner.muting?(remote)).to be(true)
    end
  end

  it 'does not carry an expired mute over to the new account of a moved account' do
    old = remote
    target = create(:actor, :remote, raw_data: { 'alsoKnownAs' => [old.ap_id] }.to_json)
    create(:mute, actor: owner, target_actor: old, expires_at: 1.hour.ago)
    allow(ActorFetcher).to receive(:new).and_return(instance_double(ActorFetcher, refresh: target))

    ProcessAccountMoveJob.perform_now(old.id, target.ap_id)

    expect(owner.mutes.where(target_actor: target)).to be_empty
  end

  it 'carries the end of a mute over to the new account of a moved account' do
    old = remote
    target = create(:actor, :remote, raw_data: { 'alsoKnownAs' => [old.ap_id] }.to_json)
    create(:mute, actor: owner, target_actor: old, expires_at: 1.hour.from_now, notifications: false)
    allow(ActorFetcher).to receive(:new).and_return(instance_double(ActorFetcher, refresh: target))

    ProcessAccountMoveJob.perform_now(old.id, target.ap_id)

    expect(owner.mutes.find_by(target_actor: target)).to have_attributes(notifications: false, expires_at: be_present)
  end
end
