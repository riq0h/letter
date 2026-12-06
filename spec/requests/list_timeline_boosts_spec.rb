# frozen_string_literal: true

require 'rails_helper'

# リストのタイムラインにメンバーのブーストを出し、排他のリストのメンバーはホームに出さない(Mastodonと同じ)
RSpec.describe 'List timelines', type: :request do
  let(:user) { create(:actor) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Test App', redirect_uri: 'https://localhost', confidential: false)
  end
  let(:access_token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application,
                                    scopes: 'read write', expires_in: 2.hours)
  end
  let(:auth) { { 'Authorization' => "Bearer #{access_token.token}" } }
  let(:member) { create(:actor, :remote) }
  let(:list) { create(:list, actor: user).tap { |list| create(:list_membership, list: list, actor: member) } }

  it 'returns the boosts of the members as boosts' do
    boosted = create(:activity_pub_object, :note, actor: create(:actor, :remote))
    reblog = create(:reblog, actor: member, object: boosted)

    get "/api/v1/timelines/list/#{list.id}", headers: auth

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to contain_exactly(
      include('id' => reblog.timeline_id, 'account' => include('id' => member.id.to_s),
              'reblog' => include('id' => boosted.id.to_s))
    )
  end

  it 'keeps the posts of the members of an exclusive list out of the home timeline' do
    create(:follow, :accepted, actor: user, target_actor: member)
    status = create(:activity_pub_object, :note, actor: member)

    put "/api/v1/lists/#{list.id}", params: { exclusive: true }, headers: auth
    expect(response.parsed_body['exclusive']).to be true
    get '/api/v1/timelines/home', headers: auth

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.pluck('id')).not_to include(status.id.to_s)
    get "/api/v1/timelines/list/#{list.id}", headers: auth
    expect(response.parsed_body.pluck('id')).to eq([status.id.to_s])
  end
end
