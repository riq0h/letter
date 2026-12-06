# frozen_string_literal: true

require 'rails_helper'

# 一覧のページング。どの一覧も max_id・since_id・min_id を同じ意味で受け取り、
# Linkヘッダの next は max_id、prev は min_id にする(Mastodonの Paginable・Api::Pagination と同じ)
RSpec.describe 'List paging', type: :request do
  let!(:user) { create(:actor, local: true) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Test App', redirect_uri: 'https://localhost', confidential: false)
  end
  let(:access_token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application,
                                    scopes: 'read write follow', expires_in: 2.hours)
  end
  let(:auth) { { 'Authorization' => "Bearer #{access_token.token}" } }

  def link_params(rel)
    url = response.headers['Link'].to_s[/<([^>]+)>; rel="#{rel}"/, 1]
    url && Rack::Utils.parse_nested_query(URI(url).query)
  end

  def response_ids
    response.parsed_body.pluck('id')
  end

  def account_ids(accounts)
    accounts.map { |account| account.id.to_s }
  end

  describe 'GET /api/v1/blocks' do
    let!(:blocks) { Array.new(4) { create(:block, actor: user, target_actor: create(:actor, :remote)) } }

    it 'returns the page right after min_id and links to its neighbours' do
      get '/api/v1/blocks', params: { min_id: blocks[0].id, limit: 2 }, headers: auth

      expect(response_ids).to eq(account_ids([blocks[2].target_actor, blocks[1].target_actor]))
      expect(link_params('prev')).to eq('min_id' => blocks[2].id.to_s, 'limit' => '2')
      expect(link_params('next')).to eq('max_id' => blocks[1].id.to_s, 'limit' => '2')
    end

    it 'returns the newest page with since_id' do
      get '/api/v1/blocks', params: { since_id: blocks[0].id, limit: 2 }, headers: auth

      expect(response_ids).to eq(account_ids([blocks[3].target_actor, blocks[2].target_actor]))
    end

    it 'reads a limit below one as one' do
      get '/api/v1/blocks', params: { limit: -3 }, headers: auth

      expect(response_ids.size).to eq(1)
    end
  end

  describe 'GET /api/v1/favourites' do
    it 'returns the page right after min_id' do
      favourites = Array.new(4) { create(:favourite, actor: user, object: create(:activity_pub_object, :note)) }

      get '/api/v1/favourites', params: { min_id: favourites[0].id, limit: 2 }, headers: auth

      expect(response_ids).to eq([favourites[2].object_id, favourites[1].object_id])
      expect(link_params('prev')).to eq('min_id' => favourites[2].id.to_s, 'limit' => '2')
    end
  end

  describe 'GET /api/v1/domain_blocks' do
    let!(:blocks) { %w[one two three].map { |name| user.domain_blocks.create!(domain: "#{name}.example") } }

    it 'links to the older page with max_id and to the newer page with min_id' do
      get '/api/v1/domain_blocks', params: { limit: 2 }, headers: auth

      expect(response.parsed_body).to eq(%w[three.example two.example])
      expect(link_params('next')).to eq('max_id' => blocks[1].id.to_s, 'limit' => '2')
      expect(link_params('prev')).to eq('min_id' => blocks[2].id.to_s, 'limit' => '2')
    end

    it 'returns the rest on the next page' do
      get '/api/v1/domain_blocks', params: { limit: 2, max_id: blocks[1].id }, headers: auth

      expect(response.parsed_body).to eq(%w[one.example])
      expect(link_params('next')).to be_nil
    end

    it 'reads a limit below one as one' do
      get '/api/v1/domain_blocks', params: { limit: -1 }, headers: auth

      expect(response.parsed_body).to eq(%w[three.example])
    end
  end

  describe 'GET /api/v1/accounts/:id/followers and /following' do
    let(:people) { Array.new(3) { create(:actor, :remote) } }

    it 'lists the followers newest follow first and pages by the follow' do
      follows = [people[2], people[0], people[1]].map { |actor| create(:follow, :accepted, actor: actor, target_actor: user) }

      get "/api/v1/accounts/#{user.id}/followers", params: { limit: 2 }, headers: auth
      expect(response_ids).to eq(account_ids([people[1], people[0]]))
      expect(link_params('next')).to eq('max_id' => follows[1].id.to_s, 'limit' => '2')

      get "/api/v1/accounts/#{user.id}/followers", params: link_params('next'), headers: auth
      expect(response_ids).to eq(account_ids([people[2]]))
    end

    it 'lists the followed accounts newest follow first and pages by the follow' do
      follows = [people[2], people[0], people[1]].map { |actor| create(:follow, :accepted, actor: user, target_actor: actor) }

      get "/api/v1/accounts/#{user.id}/following", params: { min_id: follows[0].id, limit: 1 }, headers: auth

      expect(response_ids).to eq(account_ids([people[0]]))
      expect(link_params('prev')).to eq('min_id' => follows[1].id.to_s, 'limit' => '1')
    end
  end

  describe 'GET /api/v1/statuses/:id/favourited_by and /reblogged_by' do
    let(:status) { create(:activity_pub_object, :note, actor: user) }
    let(:people) { Array.new(3) { create(:actor, :remote) } }

    it 'does not repeat the accounts on the next page of favourited_by' do
      favourites = people.map { |actor| create(:favourite, actor: actor, object: status) }

      get "/api/v1/statuses/#{status.id}/favourited_by", params: { limit: 2 }, headers: auth
      expect(response_ids).to eq(account_ids([people[2], people[1]]))
      expect(link_params('next')).to eq('max_id' => favourites[1].id.to_s, 'limit' => '2')

      get "/api/v1/statuses/#{status.id}/favourited_by", params: link_params('next'), headers: auth
      expect(response_ids).to eq(account_ids([people[0]]))
      expect(link_params('next')).to be_nil
    end

    it 'does not repeat the accounts on the next page of reblogged_by' do
      reblogs = people.map { |actor| Reblog.create!(actor: actor, object: status) }

      get "/api/v1/statuses/#{status.id}/reblogged_by", params: { limit: 2 }, headers: auth
      expect(response_ids).to eq(account_ids([people[2], people[1]]))
      expect(link_params('next')).to eq('max_id' => reblogs[1].id.to_s, 'limit' => '2')

      get "/api/v1/statuses/#{status.id}/reblogged_by", params: link_params('next'), headers: auth
      expect(response_ids).to eq(account_ids([people[0]]))
    end

    it 'leaves out the accounts the user blocks or mutes and the accounts blocking the user' do
      blocker = create(:actor, :remote)
      [*people, blocker].each { |actor| create(:favourite, actor: actor, object: status) }
      create(:block, actor: user, target_actor: people[0])
      create(:mute, actor: user, target_actor: people[1])
      create(:block, actor: blocker, target_actor: user)

      get "/api/v1/statuses/#{status.id}/favourited_by", headers: auth

      expect(response_ids).to eq(account_ids([people[2]]))
    end

    context 'with a status from another server' do
      let(:status) { create(:activity_pub_object, :note, :remote, actor: create(:actor, :remote)) }
      let(:likes) { { 'totalItems' => 2, 'orderedItems' => people.first(2).map(&:ap_id) } }

      before { allow(ActivityPubHttpClient).to receive(:fetch_object).and_return(likes) }

      it 'does not ask the other server when the only known favourite is from a blocked account' do
        create(:favourite, actor: people[0], object: status)
        create(:block, actor: user, target_actor: people[0])

        get "/api/v1/statuses/#{status.id}/favourited_by", headers: auth

        expect(response_ids).to eq([])
        expect(ActivityPubHttpClient).not_to have_received(:fetch_object)
      end

      it 'leaves the blocked accounts out of the list read from the other server' do
        create(:block, actor: user, target_actor: people[0])

        get "/api/v1/statuses/#{status.id}/favourited_by", headers: auth

        expect(ActivityPubHttpClient).to have_received(:fetch_object).with("#{status.ap_id}/likes")
        expect(response_ids).to eq(account_ids([people[1]]))
      end

      it 'does not ask the other server on a later page' do
        get "/api/v1/statuses/#{status.id}/favourited_by", params: { max_id: 1 }, headers: auth

        expect(response_ids).to eq([])
        expect(ActivityPubHttpClient).not_to have_received(:fetch_object)
      end
    end
  end

  describe 'GET /api/v1/conversations' do
    def conversation_with(minutes_ago)
      partner = create(:actor, :remote)
      message = create(:activity_pub_object, :note, :direct, actor: partner,
                                                             id: Letter::Snowflake.generate_at(minutes_ago.minutes.ago, sequence: 0))
      conversation = Conversation.create!(last_status: message, unread: false)
      [user, partner].each { |actor| conversation.conversation_participants.create!(actor: actor) }
      conversation
    end

    it 'lists by the last message and pages by its id' do
      older = conversation_with(30)
      newest = conversation_with(10)
      middle = conversation_with(20)
      older.mark_as_read!

      get '/api/v1/conversations', params: { limit: 2 }, headers: auth
      expect(response_ids).to eq([newest.id.to_s, middle.id.to_s])
      expect(link_params('next')).to eq('max_id' => middle.last_status_id, 'limit' => '2')
      expect(link_params('prev')).to eq('min_id' => newest.last_status_id, 'limit' => '2')

      get '/api/v1/conversations', params: link_params('next'), headers: auth
      expect(response_ids).to eq([older.id.to_s])
    end
  end

  describe 'GET /api/v1/scheduled_statuses' do
    it 'pages by id and links to the next page' do
      scheduled = Array.new(3) { create(:scheduled_status, actor: user) }

      get '/api/v1/scheduled_statuses', params: { limit: 2 }, headers: auth

      expect(response_ids).to eq([scheduled[2].id.to_s, scheduled[1].id.to_s])
      expect(link_params('next')).to eq('max_id' => scheduled[1].id.to_s, 'limit' => '2')
    end
  end

  describe 'GET /api/v1/accounts/search' do
    it 'reads a limit below one as one' do
      %w[momiji_a momiji_b momiji_c].each { |name| create(:actor, :remote, username: name) }

      get '/api/v1/accounts/search', params: { q: 'momiji', limit: -1 }, headers: auth

      expect(response_ids.size).to eq(1)
    end
  end
end
