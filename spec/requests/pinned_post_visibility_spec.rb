# frozen_string_literal: true

require 'rails_helper'

# フォロワー限定・DMのピン留めを、公開ページとfeaturedコレクションに本文ごと出さない
RSpec.describe 'Pinned non-public posts' do # rubocop:disable RSpec/DescribeClass
  let(:owner) { create(:actor, username: 'owner', local: true) }

  def post_with(visibility, words)
    create(:activity_pub_object, actor: owner, local: true, visibility: visibility, content: "<p>#{words}</p>")
  end

  context 'with public, followers-only and direct posts pinned' do
    let!(:public_post) { post_with('public', 'open words') }
    let!(:private_post) { post_with('private', 'followers words') }
    let!(:direct_post) { post_with('direct', 'secret words') }

    before do
      [public_post, private_post, direct_post].each { |post| create(:pinned_status, actor: owner, object: post) }
    end

    it 'embeds only the public post in the featured collection and lists the others by id' do
      get "/users/#{owner.username}/collections/featured", headers: { 'Accept' => 'application/activity+json' }

      body = JSON.parse(response.body) # rubocop:disable Rails/ResponseParsedBody
      expect(body['totalItems']).to eq(3)
      expect(body['orderedItems'].grep(Hash).pluck('id')).to eq([public_post.ap_id])
      expect(body['orderedItems'].grep(String)).to contain_exactly(private_post.ap_id, direct_post.ap_id)
      expect(response.body).not_to include('followers words')
      expect(response.body).not_to include('secret words')
    end

    it 'shows only the public post on the profile page' do
      get "/@#{owner.username}"

      expect(response).to have_http_status(:ok)
      expect(response.body).to include('open words')
      expect(response.body).not_to include('followers words')
      expect(response.body).not_to include('secret words')
    end
  end

  describe 'POST /api/v1/statuses/:id/pin' do
    let(:application) do
      Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback', confidential: false)
    end
    let(:token) do
      Doorkeeper::AccessToken.create!(resource_owner_id: owner.id, application: application, scopes: 'read write',
                                      expires_in: 2.hours)
    end

    def pin(status)
      post "/api/v1/statuses/#{status.id}/pin", headers: { 'Authorization' => "Bearer #{token.token}" }
    end

    it 'refuses to pin a direct message' do
      direct_post = post_with('direct', 'secret words')

      pin(direct_post)

      expect(response).to have_http_status(:unprocessable_content)
      expect(owner.pinned_statuses.count).to eq(0)
    end

    it 'still pins a followers-only post' do
      private_post = post_with('private', 'followers words')

      pin(private_post)

      expect(response).to have_http_status(:ok)
      expect(owner.pinned_statuses.count).to eq(1)
    end
  end
end
