# frozen_string_literal: true

require 'rails_helper'

# ログインしていないクライアントに見せるアカウントの投稿一覧は、公開と未収載(Mastodonと同じ)。
# Webのプロフィールのページと同じ範囲になる
RSpec.describe 'Statuses of an account for a client that is not logged in', type: :request do
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let!(:public_status) { create(:activity_pub_object, actor: owner, content: 'Open to everyone') }
  let!(:unlisted_status) { create(:activity_pub_object, :unlisted, actor: owner, content: 'Quietly public') }
  let!(:pinned_unlisted) { create(:activity_pub_object, :unlisted, actor: owner, content: 'Pinned quietly') }

  before do
    create(:activity_pub_object, :private, actor: owner, content: 'For my followers')
    create(:activity_pub_object, :direct, actor: owner, content: 'For one person')
    create(:pinned_status, actor: owner, object: pinned_unlisted)
  end

  def status_ids(**params)
    get "/api/v1/accounts/#{owner.id}/statuses", params: params

    expect(response).to have_http_status(:ok)
    response.parsed_body.pluck('id')
  end

  it 'lists the public and the unlisted posts, and nothing narrower' do
    expect(status_ids).to contain_exactly(public_status.id.to_s, unlisted_status.id.to_s, pinned_unlisted.id.to_s)
  end

  it 'lists an unlisted pinned post among the pinned posts' do
    expect(status_ids(pinned: true)).to eq([pinned_unlisted.id.to_s])
  end
end
