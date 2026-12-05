# frozen_string_literal: true

require 'rails_helper'

# 他人のプロフィールの投稿一覧では、ブロック・ミュート中の相手の投稿のブーストを出さない(Mastodonと同じ)
RSpec.describe 'Account statuses with boosts of hidden authors', type: :request do
  let(:user) { create(:actor) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Test App', redirect_uri: 'https://localhost', confidential: false)
  end
  let(:access_token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application,
                                    scopes: 'read', expires_in: 2.hours)
  end
  let(:auth) { { 'Authorization' => "Bearer #{access_token.token}" } }
  let(:friend) { create(:actor, :remote) }
  let(:muted_author) { create(:actor, :remote) }
  let!(:hidden_boost) { Reblog.create!(actor: friend, object: create(:activity_pub_object, :note, actor: muted_author)) }
  let!(:normal_boost) { Reblog.create!(actor: friend, object: create(:activity_pub_object, :note, actor: create(:actor, :remote))) }

  before { create(:mute, actor: user, target_actor: muted_author) }

  it 'leaves out the boost of a muted author' do
    get "/api/v1/accounts/#{friend.id}/statuses", headers: auth

    ids = response.parsed_body.pluck('id')
    expect(ids).to include(normal_boost.timeline_id)
    expect(ids).not_to include(hidden_boost.timeline_id)
  end

  it 'shows every boost on the own profile' do
    own_boost = Reblog.create!(actor: user, object: create(:activity_pub_object, :note, actor: muted_author))

    get "/api/v1/accounts/#{user.id}/statuses", headers: auth

    expect(response.parsed_body.pluck('id')).to include(own_boost.timeline_id)
  end
end
