# frozen_string_literal: true

require 'rails_helper'

# このサーバの投稿のURLで検索すると、記録から探し、検索した人が見られる投稿だけを返す
# (MastodonのResolveURLService#check_local_statusと同じ)。自分自身へ取りに行かない
RSpec.describe 'Searching a local status by its URL', type: :request do
  let(:owner) { create(:actor, username: 'owner') }
  let(:other) { create(:actor, username: 'other') }

  def search_as(actor, query)
    application = Doorkeeper::Application.create!(name: 'Test App', redirect_uri: 'https://localhost', confidential: false)
    access_token = Doorkeeper::AccessToken.create!(resource_owner_id: actor.id, application: application,
                                                   scopes: 'read', expires_in: 2.hours)
    get '/api/v2/search', params: { q: query, resolve: 'true' }, headers: { 'Authorization' => "Bearer #{access_token.token}" }
    expect(response).to have_http_status(:ok)
    response.parsed_body['statuses'].pluck('id')
  end

  before { allow(OutboundHttp).to receive(:get).and_raise('no outbound request expected') }

  it "finds the author's own followers-only post" do
    status = create(:activity_pub_object, :note, :private, actor: owner)

    expect(search_as(owner, status.ap_id)).to eq([status.id.to_s])
  end

  it 'does not show a followers-only post to someone who does not follow the author' do
    status = create(:activity_pub_object, :note, :private, actor: owner)

    expect(search_as(other, status.ap_id)).to be_empty
  end

  it 'shows a followers-only post to a follower' do
    status = create(:activity_pub_object, :note, :private, actor: owner)
    create(:follow, :accepted, actor: other, target_actor: owner)

    expect(search_as(other, status.ap_id)).to eq([status.id.to_s])
  end

  it 'finds a public post for anyone' do
    status = create(:activity_pub_object, :note, actor: owner)

    expect(search_as(other, status.ap_id)).to eq([status.id.to_s])
  end
end
