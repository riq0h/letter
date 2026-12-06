# frozen_string_literal: true

require 'rails_helper'

# 管理APIのアカウント削除。他サーバのアカウントは、投稿などと一緒にジョブで少しずつ消し、すぐに応答する
RSpec.describe 'DELETE /api/v1/admin/accounts/:id', type: :request do
  include ActiveJob::TestHelper

  let(:admin) { create(:actor, admin: true) }
  let(:remote) { create(:actor, :remote) }
  let(:headers) do
    application = Doorkeeper::Application.create!(name: 'Admin App', redirect_uri: 'https://localhost', confidential: false)
    token = Doorkeeper::AccessToken.create!(resource_owner_id: admin.id, application: application,
                                            scopes: 'admin:write', expires_in: 2.hours)
    { 'Authorization' => "Bearer #{token.token}" }
  end

  before { stub_const('DeleteRemoteActorJob::PAUSE_BETWEEN_BATCHES', 0) }

  it 'answers at once and leaves deleting the account and its posts to the job' do
    post = create(:activity_pub_object, :remote, actor: remote)

    delete "/api/v1/admin/accounts/#{remote.id}", headers: headers

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to eq({})
    expect(DeleteRemoteActorJob).to have_been_enqueued.with(remote.id)
    expect(Actor.exists?(remote.id)).to be(true)

    perform_enqueued_jobs(only: DeleteRemoteActorJob)

    expect(Actor.exists?(remote.id)).to be(false)
    expect(ActivityPubObject.exists?(post.id)).to be(false)
  end

  # このサーバのアカウントは、フォロワーへ削除を届ける管理ツールで消す。管理者でないアカウントも同じ
  it 'does not delete an account of this server' do
    local = create(:actor)
    local.update_column(:admin, false)

    delete "/api/v1/admin/accounts/#{local.id}", headers: headers

    expect(response).to have_http_status(:forbidden)
    expect(DeleteRemoteActorJob).not_to have_been_enqueued
    expect(Actor.exists?(local.id)).to be(true)
  end
end
