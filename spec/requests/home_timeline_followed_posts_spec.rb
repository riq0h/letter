# frozen_string_literal: true

require 'rails_helper'

# ホームのタイムラインを、ふだんの使われ方で確かめる: 他サーバのアカウントをフォローし、相手のサーバから
# 署名付きで届いた投稿が、ホームのフィード(home_feed_entries)を通ってAPIに出る
RSpec.describe 'Home timeline of posts delivered from followed accounts', type: :request do
  include ActiveJob::TestHelper

  let!(:owner) { create(:actor, username: 'owner', local: true) }
  let(:headers) { bearer_headers_for(owner) }
  let(:friend_and_key) { remote_actor_with_key(username: 'mika', domain: 'friend.example', ap_id: 'https://friend.example/users/mika') }
  let(:friend) { friend_and_key.first }
  let(:friend_key) { friend_and_key.last }
  let(:stranger_and_key) { remote_actor_with_key(username: 'rin', domain: 'far.example', ap_id: 'https://far.example/users/rin') }
  let(:stranger) { stranger_and_key.first }
  let(:public_audience) { 'https://www.w3.org/ns/activitystreams#Public' }

  # fields は投稿の文書に足す項目('to'・'cc'・'inReplyTo'・'tag' など)
  def note(author, number, content, fields = {})
    { 'id' => "#{author.ap_id}/notes/#{number}", 'type' => 'Note', 'attributedTo' => author.ap_id,
      'content' => "<p>#{content}</p>", 'published' => Time.now.utc.iso8601(3), 'to' => [public_audience], 'cc' => [] }.merge(fields)
  end

  def deliver_note(author, key, *)
    object = note(author, *)
    deliver_signed({ '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => "#{object['id']}/activity", 'type' => 'Create',
                     'actor' => author.ap_id, 'to' => object['to'], 'cc' => object['cc'], 'object' => object },
                   from: author, key: key)
    expect(response).to have_http_status(:accepted)
    ActivityPubObject.find_by(ap_id: object['id'])
  end

  def home(**params)
    get '/api/v1/timelines/home', params: params, headers: headers
    expect(response).to have_http_status(:ok)
    response.parsed_body
  end

  def home_texts(**)
    home(**).map { |status| Nokogiri::HTML5.fragment((status['reblog'] || status)['content']).text }
  end

  def mention_of_owner
    { 'tag' => [{ 'type' => 'Mention', 'href' => owner.ap_id, 'name' => '@owner' }] }
  end

  context 'when the follow is not accepted yet' do
    before { create(:follow, actor: owner, target_actor: friend, accepted: false) }

    it 'shows the posts of the account once its server accepts the follow' do
      follow = Follow.find_by!(actor: owner, target_actor: friend)
      deliver_note(friend, friend_key, 1, 'Sent before the follow was accepted')
      expect(home_texts).to be_empty

      accept = { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => 'https://friend.example/accepts/1', 'type' => 'Accept',
                 'actor' => friend.ap_id,
                 'object' => { 'id' => follow.follow_activity_ap_id, 'type' => 'Follow', 'actor' => owner.ap_id, 'object' => friend.ap_id } }
      perform_enqueued_jobs(only: MergeHomeFeedJob) { deliver_signed(accept, from: friend, key: friend_key, to: '/users/owner/inbox') }
      expect(follow.reload).to be_accepted

      deliver_note(friend, friend_key, 2, 'Sent after the follow was accepted')

      expect(home_texts).to eq(['Sent after the follow was accepted'])
    end
  end

  context 'when the account is followed' do
    before { create(:follow, :accepted, actor: owner, target_actor: friend) }

    it 'shows delivered posts newest first, through the home feed' do
      first = deliver_note(friend, friend_key, 1, 'First post')
      second = deliver_note(friend, friend_key, 2, 'Second post')

      expect(HomeFeedEntry.where(object_id: [first.id, second.id]).count).to eq(2)
      expect(home.pluck('id')).to eq([second.id.to_s, first.id.to_s])
      expect(home.first['account']).to include('acct' => 'mika@friend.example')
    end

    it 'does not show posts of an account that is not followed, even when they mention the owner' do
      deliver_note(friend, friend_key, 1, 'From a friend')
      deliver_note(stranger, stranger_and_key.last, 1, 'Hello from a stranger', mention_of_owner.merge('cc' => [owner.ap_id]))

      expect(home_texts).to eq(['From a friend'])
    end

    it 'leaves out direct messages and replies to accounts the owner does not follow' do
      mine = create(:activity_pub_object, actor: owner, content: 'My own post')
      HomeFeedManager.add_status(mine)
      theirs = create(:activity_pub_object, :remote, actor: stranger)

      deliver_note(friend, friend_key, 1, 'An ordinary post')
      deliver_note(friend, friend_key, 2, 'A reply to the owner',
                   mention_of_owner.merge('cc' => [owner.ap_id], 'inReplyTo' => mine.ap_id))
      deliver_note(friend, friend_key, 3, 'A reply to a stranger', { 'inReplyTo' => theirs.ap_id })
      deliver_note(friend, friend_key, 4, 'A private message', mention_of_owner.merge('to' => [owner.ap_id]))

      expect(home_texts).to eq(['A reply to the owner', 'An ordinary post', 'My own post'])
    end

    it 'narrows the feed with exclude_replies, exclude_reblogs and exclude_quotes' do
      original = deliver_note(friend, friend_key, 1, 'An ordinary post')
      deliver_note(friend, friend_key, 2, 'A reply in a thread', { 'inReplyTo' => original.ap_id })
      quoting = deliver_note(friend, friend_key, 3, 'A post that quotes')
      create(:quote_post, object: quoting, quoted_object: original, actor: friend)
      boosted = create(:activity_pub_object, :remote, actor: stranger, content: '<p>Boosted by a friend</p>')
      HomeFeedManager.add_reblog(create(:reblog, actor: friend, object: boosted))

      expect(home_texts).to eq(['Boosted by a friend', 'A post that quotes', 'A reply in a thread', 'An ordinary post'])
      expect(home_texts(exclude_replies: true)).to eq(['Boosted by a friend', 'A post that quotes', 'An ordinary post'])
      expect(home_texts(exclude_reblogs: true)).to eq(['A post that quotes', 'A reply in a thread', 'An ordinary post'])
      expect(home_texts(exclude_quotes: true)).to eq(['Boosted by a friend', 'A reply in a thread', 'An ordinary post'])
    end

    it 'pages through the feed with max_id, min_id and since_id' do
      posts = (1..5).map { |number| deliver_note(friend, friend_key, number, "Post #{number}") }

      expect(home_texts(limit: 2)).to eq(['Post 5', 'Post 4'])
      expect(home_texts(limit: 2, max_id: posts[3].id)).to eq(['Post 3', 'Post 2'])
      expect(home_texts(limit: 2, min_id: posts[0].id)).to eq(['Post 3', 'Post 2'])
      expect(home_texts(limit: 2, since_id: posts[0].id)).to eq(['Post 5', 'Post 4'])
    end

    it 'removes a post that its author deleted' do
      kept = deliver_note(friend, friend_key, 1, 'Stays')
      gone = deliver_note(friend, friend_key, 2, 'Goes away')

      delete = { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => "#{gone.ap_id}#delete", 'type' => 'Delete',
                 'actor' => friend.ap_id, 'to' => [public_audience], 'object' => { 'id' => gone.ap_id, 'type' => 'Tombstone' } }
      perform_enqueued_jobs { deliver_signed(delete, from: friend, key: friend_key) }

      expect(home.pluck('id')).to eq([kept.id.to_s])
    end

    it 'stops showing the posts after the account is unfollowed' do
      deliver_note(friend, friend_key, 1, 'While following')

      post "/api/v1/accounts/#{friend.id}/unfollow", headers: headers
      deliver_note(friend, friend_key, 2, 'After unfollowing')

      expect(home_texts).to be_empty
    end
  end
end
