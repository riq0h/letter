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

  describe 'by the status page URL (/@username/<id>)' do
    let(:base_url) { Rails.application.config.activitypub.base_url }

    it 'finds a public post for anyone, with a trailing slash, a query string or a fragment too' do
      status = create(:activity_pub_object, :note, actor: owner)

      expect(search_as(other, "#{base_url}/@owner/#{status.id}")).to eq([status.id.to_s])
      expect(search_as(other, "#{base_url}/@owner/#{status.id}/")).to eq([status.id.to_s])
      expect(search_as(other, "#{base_url}/@owner/#{status.id}?ref=share")).to eq([status.id.to_s])
      expect(search_as(other, "#{base_url}/@owner/#{status.id}#reply")).to eq([status.id.to_s])
    end

    it 'shows a followers-only post to the author and a follower, and not to others' do
      status = create(:activity_pub_object, :note, :private, actor: owner)
      url = "#{base_url}/@owner/#{status.id}"

      expect(search_as(owner, url)).to eq([status.id.to_s])
      expect(search_as(other, url)).to be_empty

      create(:follow, :accepted, actor: other, target_actor: owner)
      expect(search_as(other, url)).to eq([status.id.to_s])
    end

    it 'does not find the post under the name of another account, nor an id with no post' do
      status = create(:activity_pub_object, :note, actor: owner)
      other

      expect(search_as(owner, "#{base_url}/@other/#{status.id}")).to be_empty
      expect(search_as(owner, "#{base_url}/@owner/999999999999999999")).to be_empty
    end
  end
end
