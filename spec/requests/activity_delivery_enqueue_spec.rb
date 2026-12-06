# frozen_string_literal: true

require 'rails_helper'

# 自分の操作を相手のサーバへ伝える配送は、保存の確定の後に積む。
# モデルの保存の外から積むもの(お気に入り・フォロー解除・投票)も、差し替えなしで積まれることを確かめる
RSpec.describe 'Queuing deliveries for the owner\'s actions', type: :request do
  include ActiveJob::TestHelper

  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:headers) { bearer_headers_for(owner) }
  let(:author) do
    create(:actor, :remote, username: 'noa', domain: 'far.example', ap_id: 'https://far.example/users/noa',
                            inbox_url: 'https://far.example/users/noa/inbox')
  end

  def deliveries
    enqueued_jobs.select { |job| job[:job] == SendActivityJob }.map do |job|
      [Activity.find(job[:args].first).activity_type, job[:args].second]
    end
  end

  it 'queues the Like for the author when a post is favourited' do
    status = create(:activity_pub_object, :remote, actor: author)

    post "/api/v1/statuses/#{status.id}/favourite", headers: headers

    expect(response).to have_http_status(:ok)
    expect(deliveries).to eq([['Like', [author.inbox_url]]])
  end

  it 'queues the Undo for the followed account when it is unfollowed' do
    create(:follow, :accepted, actor: owner, target_actor: author)

    post "/api/v1/accounts/#{author.id}/unfollow", headers: headers

    expect(response).to have_http_status(:ok)
    expect(deliveries).to eq([['Undo', [author.inbox_url]]])
  end

  it 'queues the vote for the author of a poll on another server' do
    poll = create(:poll, :remote, remote_actor: author, expires_at: 1.day.from_now)

    post "/api/v1/polls/#{poll.id}/votes", params: { choices: ['0'] }, headers: headers

    expect(response).to have_http_status(:ok)
    expect(deliveries).to eq([['Create', [author.inbox_url]]])
  end

  describe 'inside a transaction' do
    let(:status) { create(:activity_pub_object, :remote, actor: author) }

    def favourite
      StatusActionOrganizer.call(owner, action_type: 'like', status: status)
    end

    it 'queues nothing until the transaction commits' do
      queued_inside = nil

      ActiveRecord::Base.transaction do
        favourite
        queued_inside = deliveries.size
      end

      expect(queued_inside).to eq(0)
      expect(deliveries.size).to eq(1)
    end

    it 'queues nothing when the transaction is rolled back' do
      ActiveRecord::Base.transaction do
        favourite
        raise ActiveRecord::Rollback
      end

      expect(deliveries).to be_empty
    end
  end
end
