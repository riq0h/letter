# frozen_string_literal: true

require 'rails_helper'

# フォロワー限定の投稿は、作者のフォロワーのほか、メンションされた相手も見られる(MastodonのStatusPolicyと同じ)
RSpec.describe 'Followers-only posts that mention the viewer', type: :request do
  let(:user) { create(:actor) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Test App', redirect_uri: 'https://localhost', confidential: false)
  end
  let(:access_token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application,
                                    scopes: 'read', expires_in: 2.hours)
  end
  let(:auth) { { 'Authorization' => "Bearer #{access_token.token}" } }
  let(:author) { create(:actor, :remote) }

  def private_post(mentioning: nil)
    create(:activity_pub_object, :note, actor: author, visibility: 'private', content: 'For followers').tap do |status|
      Mention.create!(object: status, actor: mentioning) if mentioning
    end
  end

  it 'shows a followers-only reply that mentions the viewer, without following the author' do
    status = private_post(mentioning: user)

    get "/api/v1/statuses/#{status.id}", headers: auth

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body['id']).to eq(status.id.to_s)
  end

  it 'shows it in the thread of the post as well' do
    status = private_post(mentioning: user)

    get "/api/v1/statuses/#{status.id}/context", headers: auth

    expect(response).to have_http_status(:ok)
  end

  it 'still hides a followers-only post that does not mention the viewer' do
    status = private_post

    get "/api/v1/statuses/#{status.id}", headers: auth

    expect(response).to have_http_status(:not_found)
  end

  it 'shows a followers-only post to a follower' do
    create(:follow, :accepted, actor: user, target_actor: author)
    status = private_post

    get "/api/v1/statuses/#{status.id}", headers: auth

    expect(response).to have_http_status(:ok)
  end
end
