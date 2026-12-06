# frozen_string_literal: true

require 'rails_helper'

# リストのメンバーの一覧と追加(Mastodonの Api::V1::Lists::AccountsController と同じ)
RSpec.describe 'Members of a list', type: :request do
  let(:user) { create(:actor, username: 'owner', local: true) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback', confidential: false)
  end
  let(:token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application, scopes: 'read write',
                                    expires_in: 2.hours)
  end
  let(:auth) { { 'Authorization' => "Bearer #{token.token}" } }
  let(:list) { user.lists.create!(title: 'Friends', replies_policy: 'list', exclusive: false) }

  def link_params(rel)
    url = response.headers['Link'].to_s[/<([^>]+)>; rel="#{rel}"/, 1]
    url && Rack::Utils.parse_nested_query(URI(url).query)
  end

  def ids
    response.parsed_body.pluck('id')
  end

  describe 'GET /api/v1/lists/:id/accounts' do
    let!(:members) { Array.new(5) { create(:actor, :remote).tap { |actor| list.add_member!(actor) } } }
    let(:newest_first) { members.map(&:id).sort.reverse.map(&:to_s) }

    it 'pages by account id and links to the next page' do
      get "/api/v1/lists/#{list.id}/accounts", params: { limit: 2 }, headers: auth

      expect(ids).to eq(newest_first.first(2))
      expect(link_params('next')).to eq('max_id' => newest_first[1], 'limit' => '2')
      expect(link_params('prev')).to eq('since_id' => newest_first[0], 'limit' => '2')

      get "/api/v1/lists/#{list.id}/accounts", params: link_params('next'), headers: auth
      expect(ids).to eq(newest_first[2, 2])
    end

    it 'returns every member without a Link for limit=0' do
      get "/api/v1/lists/#{list.id}/accounts", params: { limit: 0 }, headers: auth

      expect(ids).to eq(newest_first)
      expect(response.headers['Link']).to be_nil
    end

    it 'returns 40 members by default' do
      35.times { list.add_member!(create(:actor, :remote)) }

      get "/api/v1/lists/#{list.id}/accounts", headers: auth

      expect(ids.size).to eq(40)
      expect(link_params('next')).to include('limit' => '40')
    end
  end

  describe 'POST /api/v1/lists/:id/accounts' do
    let(:followed) { create(:actor, :remote) }
    let(:requested) { create(:actor, :remote) }
    let(:stranger) { create(:actor, :remote) }

    before do
      create(:follow, :accepted, actor: user, target_actor: followed)
      create(:follow, actor: user, target_actor: requested)
    end

    it 'adds followed accounts and accounts asked to follow' do
      post "/api/v1/lists/#{list.id}/accounts", params: { account_ids: [followed.id, requested.id] }, headers: auth

      expect(response).to have_http_status(:ok)
      expect(list.members.reload).to contain_exactly(followed, requested)
    end

    it 'refuses an account that is not followed and adds nothing' do
      post "/api/v1/lists/#{list.id}/accounts", params: { account_ids: [followed.id, stranger.id] }, headers: auth

      expect(response).to have_http_status(:unprocessable_content)
      expect(list.members.reload).to be_empty
    end

    it 'answers 404 for an unknown account' do
      post "/api/v1/lists/#{list.id}/accounts", params: { account_ids: [followed.id, 0] }, headers: auth

      expect(response).to have_http_status(:not_found)
      expect(list.members.reload).to be_empty
    end
  end
end
