# frozen_string_literal: true

require 'rails_helper'

# 投稿の検索は、このサーバの公開の投稿に加えて、所有者が関わった投稿(自分の投稿・お気に入り・ブックマーク・
# ブースト・投票・メンションされた投稿)からも探す(Mastodonの in:library と同じ範囲)
RSpec.describe 'Searching posts the owner interacted with', type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let(:owner) { create(:actor, username: 'owner') }
  let(:alice) { create(:actor, :remote, username: 'alice', domain: 'remote.example') }
  let(:bob) { create(:actor, :remote, username: 'bob', domain: 'other.example') }
  let(:neighbor) { create(:actor, username: 'neighbor') }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Test App', redirect_uri: 'https://localhost', confidential: false)
  end
  let(:access_token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: owner.id, application: application,
                                    scopes: 'read', expires_in: 2.hours)
  end
  let(:auth) { { 'Authorization' => "Bearer #{access_token.token}" } }

  def remote_post(text, actor: alice, **attrs)
    create(:activity_pub_object, :note, :remote, actor: actor, content: "<p>#{text}</p>", **attrs)
  end

  def local_post(text, actor: neighbor, **attrs)
    create(:activity_pub_object, :note, actor: actor, content: "<p>#{text}</p>", **attrs)
  end

  def favourited(text, **attrs)
    remote_post(text, **attrs).tap { |post| create(:favourite, actor: owner, object: post) }
  end

  def mention_owner(post)
    Mention.create!(object: post, actor: owner, ap_id: "#{post.ap_id}#mention-owner")
  end

  def search_ids(query, **params)
    get '/api/v2/search', params: { q: query, type: 'statuses', **params }, headers: auth
    expect(response).to have_http_status(:ok)
    response.parsed_body['statuses'].pluck('id')
  end

  it 'finds posts the owner favourited, bookmarked, boosted, voted in or was mentioned in, with the public local posts' do
    favourite = favourited('港町の喫茶店')
    bookmark = remote_post('港町の古書店').tap { |post| create(:bookmark, actor: owner, object: post) }
    boost = remote_post('港町の灯台').tap { |post| create(:reblog, actor: owner, object: post) }
    mention = remote_post('港町で会おう').tap { |post| mention_owner(post) }
    poll_post = remote_post('港町の名物はどれ', object_type: 'Question')
    PollVote.create!(poll: create(:poll, object: poll_post), actor: owner, choice: 0)
    local_public = local_post('港町の散歩')
    remote_post('港町の写真')
    remote_post('港町の夕焼け').tap { |post| create(:favourite, actor: bob, object: post) }

    expected = [favourite, bookmark, boost, mention, poll_post, local_public].map(&:id)
    expect(search_ids('港町')).to match_array(expected)
    expect(search_ids('港町で')).to eq([mention.id])
  end

  it 'searches only the interacted posts for in:library, and only the public local posts for in:public' do
    favourite = favourited('港町の喫茶店')
    own_private = local_post('港町の日記', actor: owner, visibility: 'private')
    own_public = local_post('港町の朝市', actor: owner)
    local_public = local_post('港町の散歩')

    expect(search_ids('港町の in:library')).to contain_exactly(favourite.id, own_private.id, own_public.id)
    expect(search_ids('in:public 港町の')).to contain_exactly(local_public.id, own_public.id)
    expect(search_ids('in:public from:me 港町の')).to eq([own_public.id])
  end

  it 'finds posts of a remote account among the interacted posts with from:' do
    favourite = favourited('港町の朝')
    mentioned = remote_post('港町の約束').tap { |post| mention_owner(post) }
    remote_post('港町の夜')
    favourited('港町の昼', actor: bob)

    expect(search_ids('from:alice@remote.example 港町')).to contain_exactly(favourite.id, mentioned.id)
    expect(search_ids('港町の朝 from:@alice@remote.example')).to eq([favourite.id])
    expect(search_ids('from:carol@remote.example 港町')).to be_empty
  end

  it 'does not show interacted posts the owner can no longer see, nor posts of blocked, muted or domain blocked accounts' do
    create(:follow, :accepted, actor: owner, target_actor: alice)
    followed_private = favourited('港町の秘密', visibility: 'private')
    favourited('港町の内緒', actor: bob, visibility: 'private')
    direct_to_owner = remote_post('港町の手紙', actor: bob, visibility: 'direct').tap { |post| mention_owner(post) }
    remote_post('港町の便り', actor: bob, visibility: 'direct').tap { |post| create(:bookmark, actor: owner, object: post) }
    blocked = create(:actor, :remote, username: 'blocked', domain: 'remote.example')
    favourited('港町の噂', actor: blocked)
    create(:block, actor: owner, target_actor: blocked)
    muted = create(:actor, :remote, username: 'muted', domain: 'remote.example')
    favourited('港町の騒ぎ', actor: muted)
    create(:mute, actor: owner, target_actor: muted)
    favourited('港町の宣伝', actor: create(:actor, :remote, username: 'spam', domain: 'blocked.example'))
    create(:domain_block, actor: owner, domain: 'blocked.example')
    blocked_neighbor = create(:actor, username: 'blocked_neighbor')
    local_post('港町の看板', actor: blocked_neighbor)
    create(:block, actor: owner, target_actor: blocked_neighbor)

    expect(search_ids('港町')).to contain_exactly(followed_private.id, direct_to_owner.id)
  end

  it 'answers the search check of Phanpy, and finds nothing without words unless the scope is the owner posts or library' do
    own = local_post('今日の日記', actor: owner, visibility: 'unlisted')
    favourite = favourited('港町の朝')

    expect(search_ids('from:me', limit: 1)).to eq([own.id])
    expect(search_ids('in:library')).to contain_exactly(own.id, favourite.id)
    expect(search_ids('-has:media')).to be_empty
    expect(search_ids('from:alice@remote.example -has:media')).to be_empty
  end

  it 'pages through the public local posts and the interacted posts in one order, within since and until' do
    oldest = travel_to(3.hours.ago) { local_post('港町の話') }
    middle = travel_to(2.hours.ago) { favourited('港町の話') }
    newest = travel_to(1.hour.ago) { local_post('港町の話') }

    pages = [0, 1, 2, 3].map { |offset| search_ids('港町の話', limit: 1, offset: offset) }

    expect(pages).to eq([[newest.id], [middle.id], [oldest.id], []])
    expect(search_ids('港町の話', until: 150.minutes.ago.iso8601)).to eq([oldest.id])
    expect(search_ids('港町の話', since: 150.minutes.ago.iso8601, until: 90.minutes.ago.iso8601)).to eq([middle.id])
  end
end
