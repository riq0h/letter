# frozen_string_literal: true

require 'rails_helper'

# フォローリクエストの承認・拒否は、リクエストした人のアカウントIDで指定する(Mastodonと同じ)
RSpec.describe 'Follow requests', type: :request do
  include ActiveJob::TestHelper

  let(:owner) { create(:actor, username: 'owner', local: true, manually_approves_followers: true) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback', confidential: false)
  end
  let(:token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: owner.id, application: application, scopes: 'read write follow',
                                    expires_in: 2.hours)
  end
  let(:auth) { { 'Authorization' => "Bearer #{token.token}" } }
  let(:requester) { create(:actor, :remote, domain: 'remote.example', ap_id: 'https://remote.example/users/alice') }
  let!(:follow) do
    # Followのidとアカウントのidがずれるように、先に別のフォローを作っておく
    create(:follow, actor: create(:actor, :remote), target_actor: create(:actor, username: 'someone', local: true))
    create(:follow, actor: requester, target_actor: owner, accepted: false,
                    follow_activity_ap_id: 'https://remote.example/follows/1')
  end

  before { Notification.create_follow_request_notification(follow) }

  it 'authorizes by the account id, sends Accept and turns the notification into a follow notification' do
    expect(follow.id).not_to eq(requester.id)

    expect { post "/api/v1/follow_requests/#{requester.id}/authorize", headers: auth }
      .to have_enqueued_job(SendAcceptJob)

    expect(response).to have_http_status(:ok)
    expect(follow.reload).to be_accepted
    expect(Notification.where(account: owner).pluck(:notification_type)).to eq(['follow'])
  end

  it 'rejects by the account id, sends Reject and removes the request notification' do
    expect { post "/api/v1/follow_requests/#{requester.id}/reject", headers: auth }
      .to have_enqueued_job(SendRejectFollowJob).with(owner.id, requester.id, 'https://remote.example/follows/1')

    expect(response).to have_http_status(:ok)
    expect(Follow.exists?(follow.id)).to be(false)
    expect(Notification.where(account: owner, notification_type: 'follow_request')).to be_empty
  end

  it 'answers 404 for an account that has not requested' do
    post "/api/v1/follow_requests/#{create(:actor, :remote).id}/authorize", headers: auth

    expect(response).to have_http_status(:not_found)
  end
end
