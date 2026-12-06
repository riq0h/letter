# frozen_string_literal: true

require 'rails_helper'

# 他サーバの投票の、締め切った後の確認(集計の取り直しと、投票した人への通知)は、こちらが票を入れたときに
# 予約する(Mastodonの VoteService#queue_final_poll_check! と同じく締切の5分後)。届いただけの投票には予約しない
RSpec.describe 'Final check of a poll from another server', type: :request do
  include ActiveJob::TestHelper

  let(:owner) { create(:actor, username: 'owner') }
  let(:remote) { create(:actor, :remote, domain: 'remote.example') }
  let(:token) do
    application = Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback', confidential: false)
    Doorkeeper::AccessToken.create!(resource_owner_id: owner.id, application: application, scopes: 'read write', expires_in: 2.hours)
  end
  let(:headers) { { 'Authorization' => "Bearer #{token.token}" } }
  let(:ends_at) { 2.days.from_now.change(usec: 0) }

  def remote_poll(expires_at: ends_at, multiple: false)
    status = create(:activity_pub_object, :question, :remote, actor: remote)
    Poll.create!(object: status, options: [{ 'title' => 'Tea', 'votes_count' => 0 }, { 'title' => 'Coffee', 'votes_count' => 0 }],
                 expires_at: expires_at, multiple: multiple, votes_count: 0, voters_count: 0)
  end

  def final_checks
    enqueued_jobs.select { |job| job[:job] == PollExpirationNotifyJob }
  end

  def vote(poll, choices)
    post "/api/v1/polls/#{poll.id}/votes", params: { choices: choices }, headers: headers
    expect(response).to have_http_status(:ok)
  end

  it 'schedules the check five minutes after the end when someone here votes' do
    poll = remote_poll

    vote(poll, ['0'])

    expect(final_checks.size).to eq(1)
    expect(final_checks.first[:args]).to eq([poll.id])
    expect(Time.zone.at(final_checks.first[:at])).to be_within(1.second).of(ends_at + 5.minutes)
  end

  it 'schedules the check only once when more choices are added later' do
    poll = remote_poll(multiple: true)

    vote(poll, ['0'])
    vote(poll, ['1'])

    expect(final_checks.size).to eq(1)
  end

  it 'schedules nothing for a poll without an end time' do
    poll = remote_poll(expires_at: nil)

    vote(poll, ['0'])

    expect(final_checks).to be_empty
  end

  it 'schedules nothing when a poll from another server is only received' do
    question = { 'id' => 'https://remote.example/questions/1', 'type' => 'Question', 'attributedTo' => remote.ap_id,
                 'content' => '<p>Tea or coffee?</p>', 'to' => ['https://www.w3.org/ns/activitystreams#Public'],
                 'published' => Time.current.iso8601, 'endTime' => ends_at.iso8601,
                 'oneOf' => [{ 'type' => 'Note', 'name' => 'Tea' }, { 'type' => 'Note', 'name' => 'Coffee' }] }

    RemoteStatusImporter.new(question, remote).import!

    expect(ActivityPubObject.find_by(ap_id: question['id']).poll.expires_at).to eq(ends_at)
    expect(final_checks).to be_empty
  end
end
