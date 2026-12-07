# frozen_string_literal: true

require 'rails_helper'

# リストに入れられるのはフォローしている(申し込んでいる)相手だけなので、フォローが消えたらリストからも外す
# (Mastodonの list_accounts は follows・follow_requests に on_delete: :cascade で付いている)
RSpec.describe 'List members whose follow is gone', type: :request do
  let!(:user) { create(:actor, username: 'owner') }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Test App', redirect_uri: 'https://localhost', confidential: false)
  end
  let(:access_token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application,
                                    scopes: 'read write follow', expires_in: 2.hours)
  end
  let(:auth) { { 'Authorization' => "Bearer #{access_token.token}" } }
  let(:friend) { create(:actor, :remote, domain: 'friend.example', ap_id: 'https://friend.example/users/friend') }
  let(:other) { create(:actor, :remote) }
  let(:list) { create(:list, actor: user) }

  def follow_and_list!(account, accepted: true, **)
    follow = create(:follow, actor: user, target_actor: account, accepted: accepted, **)
    list.add_member!(account)
    follow
  end

  def member_ids
    get "/api/v1/lists/#{list.id}/accounts", headers: auth
    response.parsed_body.pluck('id')
  end

  def list_timeline_ids
    get "/api/v1/timelines/list/#{list.id}", headers: auth
    response.parsed_body.pluck('id')
  end

  it 'drops an unfollowed account from the list and its posts from the list timeline' do
    follow_and_list!(friend)
    follow_and_list!(other)
    post_by_friend = create(:activity_pub_object, :note, actor: friend, visibility: 'public')
    post_by_other = create(:activity_pub_object, :note, actor: other, visibility: 'public')
    expect(list_timeline_ids).to contain_exactly(post_by_friend.id.to_s, post_by_other.id.to_s)

    post "/api/v1/accounts/#{friend.id}/unfollow", headers: auth

    expect(response).to have_http_status(:ok)
    expect(member_ids).to eq([other.id.to_s])
    expect(list_timeline_ids).to eq([post_by_other.id.to_s])
  end

  it 'drops a blocked account from the list' do
    follow_and_list!(friend)

    post "/api/v1/accounts/#{friend.id}/block", headers: auth

    expect(response).to have_http_status(:ok)
    expect(member_ids).to be_empty
  end

  it 'drops an account that rejects our follow request' do
    follow_id = 'https://letter.test/users/owner/follows/1'
    follow_and_list!(friend, accepted: false, follow_activity_ap_id: follow_id)
    allow(HttpSignatureVerifier).to receive(:new).and_return(instance_double(HttpSignatureVerifier, verify!: true))
    reject = { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => "#{friend.ap_id}/activities/1",
               'type' => 'Reject', 'actor' => friend.ap_id, 'object' => follow_id }

    post '/inbox', params: reject.to_json,
                   headers: { 'Content-Type' => 'application/activity+json',
                              'Signature' => %(keyId="#{friend.ap_id}#main-key",algorithm="rsa-sha256",signature="x") }

    expect(Follow.exists?(actor: user, target_actor: friend)).to be(false)
    expect(member_ids).to be_empty
  end

  it 'keeps a followed account in the list when that account stops following us' do
    follow_and_list!(friend)
    create(:follow, :accepted, actor: friend, target_actor: user).destroy!

    expect(member_ids).to eq([friend.id.to_s])
  end

  it 'leaves the lists of other users alone' do
    follow_and_list!(friend)
    someone = create(:actor)
    create(:follow, :accepted, actor: someone, target_actor: friend)
    their_list = create(:list, actor: someone)
    their_list.add_member!(friend)

    post "/api/v1/accounts/#{friend.id}/unfollow", headers: auth

    expect(their_list.members).to contain_exactly(friend)
  end
end
