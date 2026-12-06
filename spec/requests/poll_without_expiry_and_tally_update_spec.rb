# frozen_string_literal: true

require 'rails_helper'

# 投票の連合。締切のない他サーバの投票は締切なしのまま保存し、自分の投票に票が入ったときと
# 締め切ったときには、新しい集計をUpdateで配る(Mastodonと同じ)
RSpec.describe 'Polls without an end time and distribution of tallies', type: :request do
  include ActiveJob::TestHelper
  include ActiveSupport::Testing::TimeHelpers

  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:remote) do
    create(:actor, :remote, domain: 'remote.example', ap_id: 'https://remote.example/users/alice',
                            inbox_url: 'https://remote.example/users/alice/inbox')
  end
  let(:question_id) { 'https://remote.example/questions/1' }
  let(:verifier) { instance_double(HttpSignatureVerifier, verify!: true) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback', confidential: false)
  end
  let(:token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: owner.id, application: application, scopes: 'read write',
                                    expires_in: 2.hours)
  end
  let(:headers) { { 'Authorization' => "Bearer #{token.token}" } }

  before do
    allow(HttpSignatureVerifier).to receive(:new).and_return(verifier)
    allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
  end

  def question(extra = {})
    { 'id' => question_id, 'type' => 'Question', 'attributedTo' => remote.ap_id, 'content' => '<p>Tea or coffee?</p>',
      'to' => ['https://www.w3.org/ns/activitystreams#Public'], 'published' => Time.current.iso8601,
      'oneOf' => [{ 'type' => 'Note', 'name' => 'Tea', 'replies' => { 'type' => 'Collection', 'totalItems' => 2 } },
                  { 'type' => 'Note', 'name' => 'Coffee', 'replies' => { 'type' => 'Collection', 'totalItems' => 1 } }] }
      .merge(extra)
  end

  def deliver(type, object)
    activity = { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => "#{remote.ap_id}/activities/#{SecureRandom.hex(4)}",
                 'type' => type, 'actor' => remote.ap_id, 'object' => object }
    signature = %(keyId="#{remote.ap_id}#main-key",algorithm="rsa-sha256",headers="(request-target) host date",signature="x")
    post '/inbox', params: activity.to_json,
                   headers: { 'Content-Type' => 'application/activity+json', 'Signature' => signature }
  end

  def stored_poll
    ActivityPubObject.find_by!(ap_id: question_id).poll
  end

  def jobs_of(job_class)
    enqueued_jobs.select { |job| job[:job] == job_class }
  end

  describe 'a poll of another server without an end time' do
    # 共有inboxに届いた投稿は、フォローしている相手のものなど、こちらと関わりのあるものだけを保存する
    before { create(:follow, :accepted, actor: owner, target_actor: remote) }

    it 'is stored without an end time and stays open' do
      deliver('Create', question)

      expect(response).to have_http_status(:accepted)
      expect(stored_poll.expires_at).to be_nil
      expect(jobs_of(PollExpirationNotifyJob)).to be_empty

      travel_to 3.days.from_now do
        expect(stored_poll).not_to be_expired
        expect(Poll.active).to include(stored_poll)
      end
    end

    it 'is shown without an end time and can still be voted on days later' do
      deliver('Create', question)
      poll = stored_poll

      travel_to 3.days.from_now do
        get "/api/v1/polls/#{poll.id}", headers: headers
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body).to include('expires_at' => nil, 'expired' => false)

        post "/api/v1/polls/#{poll.id}/votes", params: { choices: ['0'] }, headers: headers
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body).to include('voted' => true, 'own_votes' => [0])
      end
    end

    it 'closes when an Update says it is closed' do
      deliver('Create', question)
      closed_at = 1.minute.ago.change(usec: 0)

      deliver('Update', question('closed' => closed_at.iso8601))

      expect(stored_poll.expires_at).to eq(closed_at)
      expect(stored_poll).to be_expired
      expect(jobs_of(PollExpirationNotifyJob).last[:args]).to eq([stored_poll.id])
    end

    it 'does not schedule the notification again for a poll that has already ended' do
      deliver('Create', question)
      deliver('Update', question('closed' => true))
      expect(stored_poll).to be_expired
      scheduled = jobs_of(PollExpirationNotifyJob).size
      expect(scheduled).to eq(1)

      travel_to 5.minutes.from_now do
        2.times { deliver('Update', question('closed' => true)) }
      end

      expect(response).to have_http_status(:accepted)
      expect(jobs_of(PollExpirationNotifyJob).size).to eq(scheduled)
    end

    it 'takes the end time, or a closed flag without a time, like Mastodon' do
      end_time = 2.days.from_now.change(usec: 0)

      expect(Poll.expiry_from_activitypub('endTime' => end_time.iso8601)).to eq(end_time)
      expect(Poll.expiry_from_activitypub('closed' => true)).to be_within(2.seconds).of(Time.current)
      expect(Poll.expiry_from_activitypub('closed' => false, 'endTime' => end_time.iso8601)).to eq(end_time)
      expect(Poll.expiry_from_activitypub('endTime' => 'not a time')).to be_nil
      expect(Poll.expiry_from_activitypub({})).to be_nil
    end
  end

  it 'still requires an end time for a poll of this server' do
    status = create(:activity_pub_object, actor: owner, object_type: 'Question')
    poll = build(:poll, object: status, expires_at: nil)

    expect(poll).not_to be_valid
    expect(poll.errors[:expires_at]).to be_present
  end

  describe 'a poll of this server' do
    let(:follower) do
      create(:actor, :remote, domain: 'followers.example', ap_id: 'https://followers.example/users/mio',
                              inbox_url: 'https://followers.example/users/mio/inbox',
                              shared_inbox_url: 'https://followers.example/inbox')
    end
    let(:status) { create(:activity_pub_object, actor: owner, object_type: 'Question', content: '<p>Tea or coffee?</p>') }
    let!(:poll) { create(:poll, object: status, options: [{ 'title' => 'Tea' }, { 'title' => 'Coffee' }]) }

    before { create(:follow, :accepted, actor: follower, target_actor: owner) }

    def receive_vote(name, voter: remote)
      vote = { 'id' => "#{voter.ap_id}/votes/#{SecureRandom.hex(4)}", 'type' => 'Note', 'name' => name,
               'attributedTo' => voter.ap_id, 'inReplyTo' => status.ap_id, 'to' => [owner.ap_id] }
      CreateActivityOrganizer.call({ 'type' => 'Create', 'actor' => voter.ap_id, 'object' => vote }, voter)
    end

    # 積まれたUpdateの配送(活動と宛先)
    def update_deliveries
      jobs_of(SendActivityJob).filter_map do |job|
        activity = Activity.find(job[:args].first)
        [activity, job[:args].last] if activity.activity_type == 'Update'
      end
    end

    it 'schedules one Update a few minutes after votes from other servers' do
      other_voter = create(:actor, :remote, domain: 'voters.example', ap_id: 'https://voters.example/users/ren',
                                            inbox_url: 'https://voters.example/users/ren/inbox')

      receive_vote('Tea')
      receive_vote('Coffee', voter: other_voter)

      expect(poll.poll_votes.count).to eq(2)
      scheduled = jobs_of(DistributePollUpdateJob)
      expect(scheduled.size).to eq(1)
      expect(scheduled.first[:args]).to eq([status.id])
      expect(Time.zone.at(scheduled.first[:at])).to be_within(5.seconds).of(3.minutes.from_now)
    end

    it 'schedules the Update again for votes that arrive after the tallies were sent' do
      receive_vote('Tea')
      perform_enqueued_jobs(only: DistributePollUpdateJob)
      other_voter = create(:actor, :remote, domain: 'voters.example', ap_id: 'https://voters.example/users/ren',
                                            inbox_url: 'https://voters.example/users/ren/inbox')

      receive_vote('Coffee', voter: other_voter)

      expect(jobs_of(DistributePollUpdateJob).size).to eq(1)
    end

    # 作者は自分の投票に票を入れられない(Mastodonと同じ)ので、このサーバの別のアカウントが投票する
    it 'schedules the Update when another account of this server votes through the API' do
      voter = create(:actor, username: 'voter', local: true)
      voter_token = Doorkeeper::AccessToken.create!(resource_owner_id: voter.id, application: application,
                                                    scopes: 'read write', expires_in: 2.hours)

      post "/api/v1/polls/#{poll.id}/votes", params: { choices: ['1'] }, headers: { 'Authorization' => "Bearer #{voter_token.token}" }

      expect(response).to have_http_status(:ok)
      expect(jobs_of(DistributePollUpdateJob).pluck(:args)).to eq([[status.id]])
    end

    it 'does not send tallies of a poll that hides them until it ends' do
      poll.update!(hide_totals: true)

      receive_vote('Tea')

      expect(poll.poll_votes.count).to eq(1)
      expect(jobs_of(DistributePollUpdateJob)).to be_empty
    end

    it 'sends the Update with the tallies to the followers and to the servers of the voters' do
      receive_vote('Tea')

      DistributePollUpdateJob.perform_now(status.id)

      expect(update_deliveries.size).to eq(1)
      activity, inboxes = update_deliveries.first
      expect(inboxes).to contain_exactly('https://followers.example/inbox', remote.inbox_url)
      data = SendActivityJob.new.send(:build_activity_data, activity)
      expect(data['type']).to eq('Update')
      expect(data['object']).to include('type' => 'Question', 'votersCount' => 1)
      expect(data['object']['oneOf'].map { |option| option.dig('replies', 'totalItems') }).to eq([1, 0])
      expect(data['object']).not_to have_key('updated')
    end

    it 'sends the final result when the poll ends' do
      receive_vote('Tea')
      clear_enqueued_jobs

      travel_to 2.days.from_now do
        PollExpirationNotifyJob.perform_now(poll.id)
        expect(jobs_of(DistributePollUpdateJob).pluck(:args)).to eq([[status.id]])
        expect(jobs_of(DistributePollUpdateJob).first[:at]).to be_nil

        perform_enqueued_jobs(only: DistributePollUpdateJob)
        activity, inboxes = update_deliveries.first
        expect(inboxes).to include(remote.inbox_url)
        expect(SendActivityJob.new.send(:build_activity_data, activity)['object']).to have_key('closed')
      end
    end

    it 'sends nothing for a poll of another server' do
      remote_poll = create(:poll, :remote)

      remote_poll.distribute_tallies_later
      DistributePollUpdateJob.perform_now(remote_poll.object_id)

      expect(jobs_of(DistributePollUpdateJob)).to be_empty
      expect(jobs_of(SendActivityJob)).to be_empty
    end
  end
end
