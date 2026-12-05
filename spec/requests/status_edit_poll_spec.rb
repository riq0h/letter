# frozen_string_literal: true

require 'rails_helper'

# 投稿を編集しても、投票の選択肢が変わらなければ票は残る(Mastodonと同じ)
RSpec.describe 'Editing a status with a poll', type: :request do
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:voter) { create(:actor, :remote) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback', confidential: false)
  end
  let(:token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: owner.id, application: application, scopes: 'read write',
                                    expires_in: 2.hours)
  end
  let(:status) { create(:activity_pub_object, actor: owner, local: true, visibility: 'public', content: 'Which?') }
  let!(:poll) { create(:poll, object: status, options: [{ 'title' => 'Tea' }, { 'title' => 'Coffee' }], multiple: false) }

  before { PollVote.create!(poll: poll, actor: voter, choice: 0) }

  def edit(params)
    put "/api/v1/statuses/#{status.id}", params: { status: 'Which one?' }.merge(params),
                                         headers: { 'Authorization' => "Bearer #{token.token}" }
  end

  it 'keeps the votes when the options stay the same' do
    edit(poll: { options: %w[Tea Coffee], expires_in: 86_400, multiple: false })

    expect(response).to have_http_status(:ok)
    expect(poll.reload.poll_votes.count).to eq(1)
    expect(poll.votes_count).to eq(1)
  end

  it 'clears the votes when the options change' do
    edit(poll: { options: %w[Tea Juice], expires_in: 86_400, multiple: false })

    expect(poll.reload.poll_votes.count).to eq(0)
    expect(poll.votes_count).to eq(0)
    expect(poll.option_titles).to eq(%w[Tea Juice])
  end

  it 'clears the votes when multiple choice is switched on' do
    edit(poll: { options: %w[Tea Coffee], expires_in: 86_400, multiple: true })

    expect(poll.reload.poll_votes.count).to eq(0)
    expect(poll.multiple).to be(true)
  end

  it 'removes the poll when the edit does not send one' do
    edit({})

    expect(Poll.exists?(poll.id)).to be(false)
  end
end
