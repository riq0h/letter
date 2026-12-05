# frozen_string_literal: true

require 'rails_helper'

# 投稿の保存をロックで巻き戻して保存し直しても、idとap_id、Createが指すidが食い違わない
RSpec.describe 'POST /api/v1/statuses retried after a database lock', type: :request do
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback', confidential: false)
  end
  let(:token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: owner.id, application: application, scopes: 'read write',
                                    expires_in: 2.hours)
  end

  it 'keeps the id, the ap_id and the Create in step' do
    calls = 0
    # 保存の後、同じトランザクションの中の段階(投票を作るところ)で、1回目だけロックのエラーにする
    allow_any_instance_of(Api::V1::StatusesController).to receive(:create_poll_for_status_with_data).and_wrap_original do |original, *args|
      calls += 1
      raise ActiveRecord::StatementInvalid, 'SQLite3::BusyException: database is locked' if calls == 1

      original.call(*args)
    end
    allow_any_instance_of(Api::V1::StatusesController).to receive(:sleep)

    post '/api/v1/statuses', params: { status: 'hello', poll: { options: %w[yes no], expires_in: 3600 } },
                             headers: { 'Authorization' => "Bearer #{token.token}" }

    expect(response).to have_http_status(:created)
    expect(calls).to eq(2)
    status = ActivityPubObject.find(response.parsed_body['id'])
    expect(status.ap_id).to end_with("/users/owner/posts/#{status.id}")
    expect(Activity.where(activity_type: 'Create').pluck(:object_ap_id)).to eq([status.ap_id])
  end
end
