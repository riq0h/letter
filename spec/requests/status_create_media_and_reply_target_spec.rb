# frozen_string_literal: true

require 'rails_helper'

# 投稿(予約投稿を含む)は、載せられない添付や見つからない返信先を黙って外さず、投稿そのものを断る
# (MastodonのPostStatusService#validate_media!とStatusesController#set_threadと同じ)
RSpec.describe 'Posting with media and a reply target', type: :request do
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback', confidential: false)
  end
  let(:token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: owner.id, application: application, scopes: 'read write',
                                    expires_in: 2.hours)
  end
  let(:headers) { { 'Authorization' => "Bearer #{token.token}" } }
  let(:author) { create(:actor, :remote, domain: 'remote.example', ap_id: 'https://remote.example/users/alice') }

  def post_status(params)
    post '/api/v1/statuses', params: { status: 'Hello' }.merge(params), headers: headers
  end

  def schedule_status(params)
    post_status(params.merge(scheduled_at: 1.hour.from_now.iso8601))
  end

  describe 'media_ids' do
    let!(:free) { create(:media_attachment, actor: owner, object: nil) }

    it 'refuses an id that is not one of the uploads, and posts nothing' do
      post_status(media_ids: [free.id.to_s, '999999'])

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include('Media 999999 not found or already attached to another post')
      expect(owner.objects.count).to eq(0)
      expect(free.reload.object_id).to be_nil
    end

    it 'refuses media that is already attached to another post, and leaves it there' do
      other_post = create(:activity_pub_object, actor: owner, local: true)
      used = create(:media_attachment, actor: owner, object: other_post)

      post_status(media_ids: [free.id, used.id])

      expect(response).to have_http_status(:unprocessable_content)
      expect(used.reload.object_id).to eq(other_post.id)
      expect(owner.objects.count).to eq(1)
    end

    it 'refuses media of another account' do
      foreign = create(:media_attachment, actor: create(:actor, local: true), object: nil)

      post_status(media_ids: [foreign.id])

      expect(response).to have_http_status(:unprocessable_content)
      expect(foreign.reload.object_id).to be_nil
    end

    it 'refuses media that has not finished processing' do
      free.update_column(:processed, false)

      post_status(media_ids: [free.id])

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include('not finished processing')
      expect(owner.objects.count).to eq(0)
    end

    it 'refuses an id that is not a number' do
      post_status(media_ids: ["#{free.id}abc"])

      expect(response).to have_http_status(:unprocessable_content)
      expect(free.reload.object_id).to be_nil
    end

    it 'still posts the media in the given order, once each' do
      second = create(:media_attachment, actor: owner, object: nil)

      post_status(media_ids: [second.id, free.id, second.id])

      expect(response).to have_http_status(:created)
      expect(response.parsed_body['media_attachments'].pluck('id')).to eq([second.id.to_s, free.id.to_s])
    end
  end

  describe 'in_reply_to_id' do
    it 'answers 404 and posts nothing when the post replied to does not exist' do
      post_status(in_reply_to_id: '999999999999999999')

      expect(response).to have_http_status(:not_found)
      expect(response.parsed_body['error']).to eq('The post you are trying to reply to does not appear to exist.')
      expect(owner.objects.count).to eq(0)
    end

    it 'does not take the URL of a post as its id' do
      parent = create(:activity_pub_object, :remote, actor: author, ap_id: 'https://remote.example/notes/1')

      post_status(in_reply_to_id: parent.ap_id)

      expect(response).to have_http_status(:not_found)
      expect(owner.objects.count).to eq(0)
    end

    it 'answers 404 for a followers-only post the account cannot see' do
      parent = create(:activity_pub_object, :remote, :private, actor: author, ap_id: 'https://remote.example/notes/2')

      post_status(in_reply_to_id: parent.id)

      expect(response).to have_http_status(:not_found)
      expect(owner.objects.count).to eq(0)
    end

    it 'replies to a followers-only post of an account it follows' do
      create(:follow, :accepted, actor: owner, target_actor: author)
      parent = create(:activity_pub_object, :remote, :private, actor: author, ap_id: 'https://remote.example/notes/3')

      post_status(in_reply_to_id: parent.id, visibility: 'private')

      expect(response).to have_http_status(:created)
      expect(response.parsed_body['in_reply_to_id']).to eq(parent.id.to_s)
      expect(ActivityPubObject.find(response.parsed_body['id']).in_reply_to_ap_id).to eq(parent.ap_id)
    end
  end

  describe 'scheduling' do
    it 'refuses to schedule a status with media that is not one of the uploads' do
      schedule_status(media_ids: ['999999'])

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include('Media 999999 not found or already attached to another post')
      expect(ScheduledStatus.count).to eq(0)
    end

    it 'refuses to schedule a reply to a post that does not exist' do
      schedule_status(in_reply_to_id: '999999999999999999')

      expect(response).to have_http_status(:not_found)
      expect(ScheduledStatus.count).to eq(0)
    end

    it 'does not publish a scheduled reply whose parent was deleted, and drops the scheduled status' do
      parent = create(:activity_pub_object, :remote, actor: author, ap_id: 'https://remote.example/notes/4')
      schedule_status(in_reply_to_id: parent.id)
      expect(response).to have_http_status(:created)
      scheduled = ScheduledStatus.find(response.parsed_body['id'])

      parent.destroy!

      expect(scheduled.publish!).to be_nil
      expect(ScheduledStatus.exists?(scheduled.id)).to be(false)
      expect(owner.objects.count).to eq(0)
    end

    it 'publishes a scheduled reply as a reply' do
      parent = create(:activity_pub_object, :remote, actor: author, ap_id: 'https://remote.example/notes/5')
      schedule_status(in_reply_to_id: parent.id)

      status = ScheduledStatus.find(response.parsed_body['id']).publish!

      expect(status.in_reply_to_ap_id).to eq(parent.ap_id)
    end
  end
end
