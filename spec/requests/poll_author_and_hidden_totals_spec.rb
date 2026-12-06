# frozen_string_literal: true

require 'rails_helper'

# 自分の投票: 作者には投票済み(voted)として結果を見せ、作者の票は受け付けない。集計を隠す投票は、
# 締め切るまで各選択肢の票数を出さない(APIでも、配る文書でも。Mastodonと同じ)
RSpec.describe 'Polls of the user', type: :request do
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback', confidential: false)
  end
  let(:token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: owner.id, application: application, scopes: 'read write',
                                    expires_in: 2.hours)
  end
  let(:auth) { { 'Authorization' => "Bearer #{token.token}" } }
  let(:status) { create(:activity_pub_object, actor: owner, object_type: 'Question', content: '<p>Tea or coffee?</p>') }
  let!(:poll) { create(:poll, object: status, options: [{ 'title' => 'Tea' }, { 'title' => 'Coffee' }]) }

  it 'shows the poll as voted to its author' do
    get "/api/v1/statuses/#{status.id}", headers: auth
    expect(response.parsed_body['poll']).to include('voted' => true, 'own_votes' => [])

    get "/api/v1/polls/#{poll.id}", headers: auth
    expect(response.parsed_body).to include('voted' => true, 'own_votes' => [])
  end

  it 'refuses a vote of the author' do
    post "/api/v1/polls/#{poll.id}/votes", params: { choices: ['0'] }, headers: auth

    expect(response).to have_http_status(:unprocessable_content)
    expect(poll.poll_votes.count).to eq(0)
  end

  describe 'a poll that hides the totals until it ends' do
    let(:voter) { create(:actor, :remote) }

    before do
      poll.update!(hide_totals: true)
      poll.poll_votes.create!(actor: voter, choice: 0)
    end

    it 'does not show the votes of each option before the end' do
      get "/api/v1/polls/#{poll.id}", headers: auth

      expect(response.parsed_body['options']).to eq([{ 'title' => 'Tea', 'votes_count' => nil },
                                                     { 'title' => 'Coffee', 'votes_count' => nil }])
      document = ActivityPubObjectSerializer.new(status.reload).to_activitypub
      expect(document['oneOf'].map { |option| option['replies']['totalItems'] }).to eq([nil, nil])
    end

    it 'shows them after the end' do
      poll.update_column(:expires_at, 1.minute.ago)

      get "/api/v1/polls/#{poll.id}", headers: auth

      expect(response.parsed_body['options'].pluck('votes_count')).to eq([1, 0])
      document = ActivityPubObjectSerializer.new(status.reload).to_activitypub
      expect(document['oneOf'].map { |option| option['replies']['totalItems'] }).to eq([1, 0])
    end
  end
end
