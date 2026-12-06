# frozen_string_literal: true

require 'rails_helper'
require 'fugit'

# 予約投稿は、APIからの投稿と同じ処理で公開され、時刻の変更にも従う
RSpec.describe 'Publishing scheduled statuses', type: :request do
  include ActiveJob::TestHelper

  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback', confidential: false)
  end
  let(:token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: owner.id, application: application, scopes: 'read write',
                                    expires_in: 2.hours)
  end
  let(:auth) { { 'Authorization' => "Bearer #{token.token}" } }

  def schedule(scheduled_at: 1.hour.from_now, params: { 'status' => 'later' }, media_attachment_ids: [])
    owner.scheduled_statuses.create!(scheduled_at: scheduled_at, params: params, media_attachment_ids: media_attachment_ids)
  end

  def make_due(scheduled)
    scheduled.update_column(:scheduled_at, 1.minute.ago)
    scheduled
  end

  describe 'the scheduler' do
    it 'does not enqueue a job when a status is scheduled' do
      expect { schedule }.not_to have_enqueued_job(PublishScheduledStatusJob)
    end

    it 'enqueues a job at the scheduled time for statuses due within the minimum offset' do
      soon = schedule
      soon.update_column(:scheduled_at, 3.minutes.from_now)
      overdue = make_due(schedule)
      later = schedule(scheduled_at: 1.hour.from_now)

      ScheduledStatusesSchedulerJob.perform_now

      expect(PublishScheduledStatusJob).to have_been_enqueued.with(soon.id).at(soon.reload.scheduled_at)
      expect(PublishScheduledStatusJob).to have_been_enqueued.with(overdue.id)
      expect(PublishScheduledStatusJob).not_to have_been_enqueued.with(later.id)
    end

    it 'runs every five minutes in production, like Mastodon' do
      task = YAML.load_file(Rails.root.join('config/recurring.yml'), aliases: true).dig('production', 'scheduled_statuses_scheduler')

      expect(task).to include('class' => 'ScheduledStatusesSchedulerJob')
      expect(Fugit.parse(task['schedule']).rough_frequency).to eq(300)
    end
  end

  describe 'a changed time' do
    it 'does not publish at the old time after the status was moved later' do
      scheduled = make_due(schedule)

      put "/api/v1/scheduled_statuses/#{scheduled.id}", params: { scheduled_at: 2.hours.from_now.iso8601 }, headers: auth
      expect(response).to have_http_status(:ok)

      expect { PublishScheduledStatusJob.perform_now(scheduled.id) }.not_to change(ActivityPubObject, :count)
      expect(ScheduledStatus.exists?(scheduled.id)).to be(true)
    end

    it 'publishes once the new, earlier time has come' do
      scheduled = schedule(scheduled_at: 3.hours.from_now)
      scheduled.update_column(:scheduled_at, 1.minute.ago)

      perform_enqueued_jobs { ScheduledStatusesSchedulerJob.perform_now }

      expect(ScheduledStatus.exists?(scheduled.id)).to be(false)
      expect(owner.objects.pluck(:content_plaintext)).to eq(['later'])
    end
  end

  describe 'publishing' do
    it 'publishes a scheduled status only once when two runs overlap' do
      scheduled = make_due(schedule)
      stale_copy = ScheduledStatus.find(scheduled.id)

      first = scheduled.publish!
      second = stale_copy.publish!

      expect(first).to be_a(ActivityPubObject)
      expect(second).to be_nil
      expect(owner.objects.count).to eq(1)
    end

    it 'puts a scheduled direct message into the conversation with the mentioned account' do
      friend = create(:actor, username: 'friend', local: true)
      scheduled = schedule(params: { 'status' => '@friend hello', 'visibility' => 'direct' })

      status = scheduled.publish!

      expect(status.conversation).to be_present
      expect(status.conversation.participants).to contain_exactly(owner, friend)
      expect(status.conversation.last_status).to eq(status)
    end

    # 予約の後に別の投稿に付いた添付は取らず、予約も公開しない(Mastodonと同じ)
    it 'does not take media that was attached to another post after scheduling, and publishes nothing' do
      used = create(:media_attachment, actor: owner, object: nil)
      free = create(:media_attachment, actor: owner, object: nil)
      scheduled = schedule(media_attachment_ids: [used.id, free.id])
      other_post = create(:activity_pub_object, actor: owner, local: true)
      used.update!(object: other_post)

      expect(scheduled.publish!).to be_nil

      expect(used.reload.object_id).to eq(other_post.id)
      expect(free.reload.object_id).to be_nil
      expect(ScheduledStatus.exists?(scheduled.id)).to be(false)
      expect(owner.objects.count).to eq(1)
    end

    it 'schedules and publishes a status with media and no text' do
      media = create(:media_attachment, actor: owner, object: nil)

      post '/api/v1/statuses', params: { scheduled_at: 1.hour.from_now.iso8601, media_ids: [media.id.to_s] }, headers: auth
      expect(response).to have_http_status(:created)

      status = ScheduledStatus.find(response.parsed_body['id']).publish!
      expect(status.media_attachments.pluck(:id)).to eq([media.id])
      expect(status.content).to be_blank
    end

    it 'refuses to schedule a status with neither text nor media' do
      post '/api/v1/statuses', params: { scheduled_at: 1.hour.from_now.iso8601 }, headers: auth

      expect(response).to have_http_status(:unprocessable_content)
    end

    it 'refuses to schedule a poll that could not be created' do
      post '/api/v1/statuses', params: { status: 'poll', scheduled_at: 1.hour.from_now.iso8601,
                                         poll: { options: ['only one'], expires_in: 3600 } }, headers: auth

      expect(response).to have_http_status(:unprocessable_content)
      expect(ScheduledStatus.count).to eq(0)
    end

    it 'adds the published status to the home timeline after the transaction' do
      scheduled = make_due(schedule)
      in_transaction = nil
      allow(HomeFeedManager).to receive(:add_status) { in_transaction = ActiveRecord::Base.connection.open_transactions }
      outside = ActiveRecord::Base.connection.open_transactions

      scheduled.publish!

      expect(in_transaction).to eq(outside)
    end

    it 'publishes every due status from the rake entry point and counts them' do
      make_due(schedule)
      make_due(schedule)
      schedule

      expect(ScheduledStatus.publish_due!).to eq([2, 0])
      expect(ScheduledStatus.count).to eq(1)
    end
  end

  describe 'POST /api/v1/statuses' do
    it 'answers 422 instead of an empty response when the poll is invalid' do
      post '/api/v1/statuses', params: { status: 'poll', poll: { options: ['only one'], expires_in: 3600 } }, headers: auth

      expect(response).to have_http_status(:unprocessable_content)
      expect(owner.objects.count).to eq(0)
    end

    it 'still puts a direct message into its conversation' do
      friend = create(:actor, username: 'friend', local: true)

      post '/api/v1/statuses', params: { status: '@friend hello', visibility: 'direct' }, headers: auth

      expect(response).to have_http_status(:created)
      status = ActivityPubObject.find(response.parsed_body['id'])
      expect(status.conversation.participants).to contain_exactly(owner, friend)
    end
  end

  describe 'GET /api/v1/scheduled_statuses' do
    it 'lists a status whose time has passed and that is not published yet' do
      overdue = make_due(schedule)

      get '/api/v1/scheduled_statuses', headers: auth

      expect(response.parsed_body.pluck('id')).to eq([overdue.id.to_s])
    end
  end

  describe 'GET /:id for posts whose ap_id is directly under the domain' do
    let(:base_url) { Rails.application.config.activitypub.base_url }
    let(:legacy_post) do
      create(:activity_pub_object, actor: owner, local: true, visibility: 'public', ap_id: "#{base_url}/115000000000000001")
    end

    it 'serves the post as ActivityPub with the same id' do
      get URI(legacy_post.ap_id).path, headers: { 'Accept' => 'application/activity+json' }

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq('application/activity+json')
      expect(response.body).to include(%("id":"#{legacy_post.ap_id}"))
    end

    it 'sends a browser to the page of the post' do
      get URI(legacy_post.ap_id).path, headers: { 'Accept' => 'text/html' }

      expect(response).to redirect_to("/@owner/#{legacy_post.id}")
    end

    it 'does not reveal a followers-only post or an unknown id' do
      private_post = create(:activity_pub_object, actor: owner, local: true, visibility: 'private',
                                                  ap_id: "#{base_url}/115000000000000002")

      get URI(private_post.ap_id).path, headers: { 'Accept' => 'application/activity+json' }
      expect(response).to have_http_status(:not_found)

      get '/115000000000000003', headers: { 'Accept' => 'application/activity+json' }
      expect(response).to have_http_status(:not_found)
    end

    it 'answers a browser asking for an unknown id like any other unknown path' do
      get '/115000000000000003', headers: { 'Accept' => 'text/html' }

      expect(response).to have_http_status(:not_found)
      expect(response.media_type).to eq('text/plain')
      expect(response.body).to eq('Not Found')
    end
  end
end
