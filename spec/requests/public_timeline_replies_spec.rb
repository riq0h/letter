# frozen_string_literal: true

require 'rails_helper'

# 公開タイムライン(ローカル・連合)の返信。MastodonのPublicFeed(Status.without_replies)と同じく、
# 返信は作者が自分だけで続けたスレッドのものだけを載せ、ログインしていてもいなくても同じ投稿が並ぶ
RSpec.describe 'Replies in the public timelines', type: :request do
  let(:viewer) { create(:actor, local: true) }
  let(:alice) { create(:actor, local: true) }
  let(:bob) { create(:actor, :remote) }
  let(:auth) do
    application = Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback',
                                                  confidential: false)
    token = Doorkeeper::AccessToken.create!(resource_owner_id: viewer.id, application: application, scopes: 'read',
                                            expires_in: 2.hours)
    { 'Authorization' => "Bearer #{token.token}" }
  end

  let!(:alice_post) { create(:activity_pub_object, :note, actor: alice) }
  let!(:bob_post) { create(:activity_pub_object, :note, :remote, actor: bob) }
  let!(:alice_thread) { create(:activity_pub_object, :note, actor: alice, in_reply_to_ap_id: alice_post.ap_id) }
  let!(:bob_thread) { create(:activity_pub_object, :note, :remote, actor: bob, in_reply_to_ap_id: bob_post.ap_id) }

  # ほかの人への返信と、返信先が手元に無い返信
  before do
    create(:activity_pub_object, :note, actor: alice, in_reply_to_ap_id: bob_post.ap_id)
    create(:activity_pub_object, :note, :remote, actor: bob, in_reply_to_ap_id: alice_post.ap_id)
    create(:activity_pub_object, :note, :remote, actor: bob, in_reply_to_ap_id: 'https://far.example/notes/1')
  end

  def timeline_ids(params = {}, headers = {})
    get '/api/v1/timelines/public', params: params, headers: headers
    expect(response).to have_http_status(:ok)
    response.parsed_body.pluck('id')
  end

  it 'lists posts and thread continuations, but not replies to other people, without a login' do
    expect(timeline_ids).to contain_exactly(alice_post.id.to_s, bob_post.id.to_s, alice_thread.id.to_s, bob_thread.id.to_s)
    expect(timeline_ids(local: 'true')).to contain_exactly(alice_post.id.to_s, alice_thread.id.to_s)
    expect(timeline_ids(remote: 'true')).to contain_exactly(bob_post.id.to_s, bob_thread.id.to_s)
  end

  it 'lists every post of a thread its author continued alone' do
    third = create(:activity_pub_object, :note, actor: alice, in_reply_to_ap_id: alice_thread.ap_id)

    expect(timeline_ids(local: 'true')).to contain_exactly(alice_post.id.to_s, alice_thread.id.to_s, third.id.to_s)
  end

  it 'leaves out a post its author added under their own reply to someone else' do
    to_bob = create(:activity_pub_object, :note, actor: alice, in_reply_to_ap_id: bob_post.ap_id)
    create(:activity_pub_object, :note, actor: alice, in_reply_to_ap_id: to_bob.ap_id)
    to_unknown = create(:activity_pub_object, :note, actor: alice, in_reply_to_ap_id: 'https://far.example/notes/2')
    create(:activity_pub_object, :note, actor: alice, in_reply_to_ap_id: to_unknown.ap_id)

    expect(timeline_ids(local: 'true')).to contain_exactly(alice_post.id.to_s, alice_thread.id.to_s)
  end

  it 'lists the same posts for a logged-in viewer who follows the people replied to' do
    create(:follow, actor: viewer, target_actor: alice, accepted: true)
    create(:follow, actor: viewer, target_actor: bob, accepted: true)

    expect(timeline_ids({}, auth)).to contain_exactly(alice_post.id.to_s, bob_post.id.to_s, alice_thread.id.to_s,
                                                      bob_thread.id.to_s)
  end

  it 'lists a thread continuation for a logged-in viewer who does not follow its author' do
    expect(timeline_ids({ remote: 'true' }, auth)).to contain_exactly(bob_post.id.to_s, bob_thread.id.to_s)
  end
end
