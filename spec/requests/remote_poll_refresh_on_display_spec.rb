# frozen_string_literal: true

require 'rails_helper'

# 他サーバの投票は、表示したときに、最後に受け取った・取得したのが締切より前で、そこから2分以上たっていれば、
# 元のサーバから取り直す(Mastodonの Api::V1::PollsController#refresh_poll と Poll#possibly_stale? と同じ条件。
# 間隔はMastodonの1分の2倍)。取り直しは pull のキューのジョブで行い、表示の応答は待たない
RSpec.describe 'Refreshing polls of other servers when they are shown', type: :request do
  include ActiveJob::TestHelper
  include ActiveSupport::Testing::TimeHelpers

  let(:owner) { create(:actor, username: 'owner') }
  let(:author) { create(:actor, :remote, domain: 'remote.example', ap_id: 'https://remote.example/users/alice') }
  let(:token) do
    application = Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback', confidential: false)
    Doorkeeper::AccessToken.create!(resource_owner_id: owner.id, application: application, scopes: 'read write', expires_in: 1.week)
  end
  let(:headers) { { 'Authorization' => "Bearer #{token.token}" } }
  let(:status) { create(:activity_pub_object, :question, :remote, actor: author, ap_id: 'https://remote.example/questions/1') }

  before { allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new) }

  def remote_poll(expires_at:, last_fetched_at:, on: status)
    Poll.create!(object: on, options: [{ 'title' => 'Tea', 'votes_count' => 1 }, { 'title' => 'Coffee', 'votes_count' => 0 }],
                 expires_at: expires_at, votes_count: 1, voters_count: 1, last_fetched_at: last_fetched_at)
  end

  def refreshes
    enqueued_jobs.select { |job| job[:job] == RefreshRemotePollJob }
  end

  def question(id, counts, extra = {})
    { 'id' => id, 'type' => 'Question', 'attributedTo' => author.ap_id, 'content' => '<p>Tea or coffee?</p>',
      'to' => ['https://www.w3.org/ns/activitystreams#Public'], 'votersCount' => counts.sum,
      'oneOf' => [{ 'type' => 'Note', 'name' => 'Tea', 'replies' => { 'type' => 'Collection', 'totalItems' => counts[0] } },
                  { 'type' => 'Note', 'name' => 'Coffee', 'replies' => { 'type' => 'Collection', 'totalItems' => counts[1] } }] }
      .merge(extra)
  end

  describe 'GET /api/v1/polls/:id' do
    it 'fetches a poll last fetched over two minutes ago again in a job on the pull queue, without waiting for it' do
      poll = remote_poll(expires_at: 1.day.from_now, last_fetched_at: 3.minutes.ago)
      expect(OutboundHttp).not_to receive(:get)

      get "/api/v1/polls/#{poll.id}", headers: headers

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body['options'].pluck('votes_count')).to eq([1, 0])
      expect(refreshes.map { |job| [job[:args], job[:queue]] }).to eq([[[poll.id, owner.id], 'pull']])
    end

    it 'fetches the same poll at most once in two minutes' do
      poll = remote_poll(expires_at: 1.day.from_now, last_fetched_at: 3.minutes.ago)

      2.times { get "/api/v1/polls/#{poll.id}", headers: headers }
      expect(refreshes.size).to eq(1)

      travel_to(Poll::REFRESH_INTERVAL.from_now + 1.second) { get "/api/v1/polls/#{poll.id}", headers: headers }
      expect(refreshes.size).to eq(2)
    end

    it 'leaves a poll fetched in the last two minutes, a poll fetched after its end and a poll of this server' do
      other = create(:activity_pub_object, :question, :remote, actor: author, ap_id: 'https://remote.example/questions/2')
      polls = [remote_poll(expires_at: 1.day.from_now, last_fetched_at: 1.minute.ago),
               remote_poll(expires_at: 2.hours.ago, last_fetched_at: 1.hour.ago, on: other),
               create(:poll, object: create(:activity_pub_object, :question, actor: owner))]

      polls.each { |poll| get "/api/v1/polls/#{poll.id}", headers: headers }

      expect(response).to have_http_status(:ok)
      expect(refreshes).to be_empty
    end
  end

  describe 'showing a post with a poll' do
    it 'fetches an ended poll whose final tally has not been fetched' do
      poll = remote_poll(expires_at: 1.hour.ago, last_fetched_at: 2.hours.ago)

      get "/api/v1/statuses/#{status.id}", headers: headers

      expect(response).to have_http_status(:ok)
      expect(refreshes.pluck(:args)).to eq([[poll.id, owner.id]])
    end

    # 締め切る前の投票は、投票のAPIで表示したときだけ取り直す(タイムラインを読むたびには取りに行かない)
    it 'does not fetch a poll that is still open' do
      remote_poll(expires_at: 1.day.from_now, last_fetched_at: 1.hour.ago)

      get "/api/v1/statuses/#{status.id}", headers: headers

      expect(response).to have_http_status(:ok)
      expect(refreshes).to be_empty
    end
  end

  describe 'fetching from the origin' do
    let(:client) { ActivityPubHttpClient.new }

    before do
      allow(ActivityPubHttpClient).to receive(:new).and_return(client)
      allow(client).to receive(:validate_url_for_ssrf!).and_return(true)
    end

    def origin_answers(document)
      response = instance_double(OutboundHttp::Response, code: 200, success?: true, body: document.to_json,
                                                         headers: { 'content-type' => 'application/activity+json' })
      allow(OutboundHttp).to receive(:get).with(status.ap_id, anything).and_return(response)
    end

    def origin_does_not_answer
      allow(OutboundHttp).to receive(:get).with(status.ap_id, anything).and_raise(Net::OpenTimeout)
    end

    def show_and_fetch(path)
      get path, headers: headers
      perform_enqueued_jobs(only: RefreshRemotePollJob)
      clear_enqueued_jobs
    end

    it 'takes the final tally from the origin, signed by the viewer, and does not fetch the poll again' do
      ends_at = 1.hour.ago.change(usec: 0)
      poll = remote_poll(expires_at: ends_at, last_fetched_at: 2.hours.ago)
      origin_answers(question(status.ap_id, [3, 5], 'closed' => ends_at.iso8601))

      show_and_fetch("/api/v1/statuses/#{status.id}")

      expect(OutboundHttp).to have_received(:get)
        .with(status.ap_id, hash_including(headers: hash_including('Signature' => include(%(keyId="#{owner.ap_id}#main-key")))))
      get "/api/v1/polls/#{poll.id}", headers: headers
      expect(response.parsed_body).to include('expired' => true, 'votes_count' => 8, 'voters_count' => 8)
      expect(response.parsed_body['options'].pluck('votes_count')).to eq([3, 5])
      travel_to(1.day.from_now) { get "/api/v1/statuses/#{status.id}", headers: headers }
      expect(refreshes).to be_empty
    end

    it 'does not fetch again a poll whose final tally the check after its end has fetched' do
      ends_at = 1.hour.from_now.change(usec: 0)
      poll = remote_poll(expires_at: ends_at, last_fetched_at: 1.minute.ago)
      poll.poll_votes.create!(actor: owner, choice: 0)
      origin_answers(question(status.ap_id, [3, 5], 'closed' => ends_at.iso8601))

      travel_to(ends_at + 5.minutes) do
        PollExpirationNotifyJob.perform_now(poll.id)
        get "/api/v1/statuses/#{status.id}", headers: headers
      end

      expect(response.parsed_body['poll']['options'].pluck('votes_count')).to eq([3, 5])
      expect(refreshes).to be_empty
    end

    # 締め切った投票の最終の票数を取れなかったとき(相手のサーバが応答しないなど)は、投稿を表示するたびには
    # 取りに行かず、1時間あける
    it 'waits an hour before fetching again an ended poll whose final tally could not be fetched' do
      remote_poll(expires_at: 1.hour.ago, last_fetched_at: 2.hours.ago)
      origin_does_not_answer

      show_and_fetch("/api/v1/statuses/#{status.id}")
      expect(OutboundHttp).to have_received(:get).once

      travel_to(30.minutes.from_now) { get "/api/v1/statuses/#{status.id}", headers: headers }
      expect(refreshes).to be_empty
      travel_to(Poll::RETRY_INTERVAL_AFTER_END.from_now + 1.second) { get "/api/v1/statuses/#{status.id}", headers: headers }
      expect(refreshes.size).to eq(1)
    end

    # 締め切る前の投票は、取れなかったときも、2分たてば投票の表示でまた取りに行く
    it 'fetches an open poll again two minutes after a failed fetch' do
      poll = remote_poll(expires_at: 1.day.from_now, last_fetched_at: 1.hour.ago)
      origin_does_not_answer

      show_and_fetch("/api/v1/polls/#{poll.id}")
      expect(OutboundHttp).to have_received(:get).once

      travel_to(Poll::REFRESH_INTERVAL.from_now + 1.second) { get "/api/v1/polls/#{poll.id}", headers: headers }
      expect(refreshes.size).to eq(1)
    end

    # 取り直した文書が、作者の違うものや、消された投稿の Tombstone なら、票数も取得の時刻も変えない
    it 'takes nothing from a document by someone else or a Tombstone' do
      poll = remote_poll(expires_at: 1.hour.ago, last_fetched_at: 2.hours.ago)
      fetched_at = poll.reload.last_fetched_at

      [{ 'attributedTo' => 'https://remote.example/users/mallory' }, { 'type' => 'Tombstone' }].each do |difference|
        origin_answers(question(status.ap_id, [9, 9], difference))
        RefreshRemotePollJob.perform_now(poll.id, owner.id)

        expect(poll.reload.options.pluck('votes_count')).to eq([1, 0])
        expect(poll.last_fetched_at).to eq(fetched_at)
      end
    end
  end

  describe 'a poll delivered by its author' do
    let(:question_id) { 'https://remote.example/questions/9' }
    let(:verifier) { instance_double(HttpSignatureVerifier, verify!: true) }

    before do
      allow(HttpSignatureVerifier).to receive(:new).and_return(verifier)
      # 共有inboxに届いた投稿は、フォローしている相手のものなど、こちらと関わりのあるものだけを保存する
      create(:follow, :accepted, actor: owner, target_actor: author)
    end

    def deliver(type, object)
      activity = { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => "#{author.ap_id}/activities/#{SecureRandom.hex(4)}",
                   'type' => type, 'actor' => author.ap_id, 'object' => object }
      signature = %(keyId="#{author.ap_id}#main-key",algorithm="rsa-sha256",headers="(request-target) host date",signature="x")
      post '/inbox', params: activity.to_json, headers: { 'Content-Type' => 'application/activity+json', 'Signature' => signature }
      expect(response).to have_http_status(:accepted)
    end

    def show_post
      get "/api/v1/statuses/#{ActivityPubObject.find_by!(ap_id: question_id).id}", headers: headers
      expect(response).to have_http_status(:ok)
    end

    it 'is fetched after its end when no Update brought the final tally' do
      deliver('Create', question(question_id, [1, 0], 'endTime' => 1.hour.from_now.iso8601))

      travel_to(2.hours.from_now) { show_post }

      expect(refreshes.size).to eq(1)
    end

    it 'is not fetched after its end when an Update brought the final tally' do
      ends_at = 1.hour.from_now.change(usec: 0)
      deliver('Create', question(question_id, [1, 0], 'endTime' => ends_at.iso8601))

      travel_to(2.hours.from_now) do
        deliver('Update', question(question_id, [3, 5], 'endTime' => ends_at.iso8601, 'closed' => ends_at.iso8601))
        show_post
      end

      expect(response.parsed_body['poll']['options'].pluck('votes_count')).to eq([3, 5])
      expect(refreshes).to be_empty
    end

    it 'is not fetched when it arrived after its end' do
      deliver('Create', question(question_id, [3, 5], 'closed' => 1.hour.ago.iso8601))

      travel_to(1.day.from_now) { show_post }

      expect(refreshes).to be_empty
    end
  end
end
