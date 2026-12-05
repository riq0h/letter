# frozen_string_literal: true

require 'rails_helper'

# ブロックするとフォローも外れるので、その相手の投稿とブーストをホームから外す(Mastodonと同じ)
RSpec.describe 'Blocking a followed account', type: :request do
  let!(:user) { create(:actor) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Test App', redirect_uri: 'https://localhost', confidential: false)
  end
  let(:access_token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application,
                                    scopes: 'read write follow', expires_in: 2.hours)
  end
  let(:auth) { { 'Authorization' => "Bearer #{access_token.token}" } }
  let(:friend) { create(:actor, :remote) }

  it "removes the account's posts from the home timeline" do
    create(:follow, :accepted, actor: user, target_actor: friend)
    HomeFeedManager.add_status(create(:activity_pub_object, :note, actor: friend, visibility: 'public'))
    expect(HomeFeedEntry.where(actor_id: friend.id)).to exist

    post "/api/v1/accounts/#{friend.id}/block", headers: auth

    expect(response).to have_http_status(:ok)
    expect(HomeFeedEntry.where(actor_id: friend.id)).not_to exist
  end
end
