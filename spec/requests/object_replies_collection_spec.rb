# frozen_string_literal: true

require 'rails_helper'

# このサーバの投稿が名乗る replies コレクション。他サーバは、投稿の文書に埋め込まれた最初のページから
# next をたどって、作者自身の返信(スレッドの続き)と、ほかの人の返信を集める
RSpec.describe 'Replies collection of own posts', type: :request do
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:post_object) { create(:activity_pub_object, actor: owner) }
  let(:kana) { create(:actor, :remote, username: 'kana') }
  let(:collection_id) { "#{Rails.application.config.activitypub.base_url}/users/owner/posts/#{post_object.id}/replies" }
  # 取り出すたびに新しくなる、返信のid
  let(:reply_ids) do
    time = 1.hour.ago
    Enumerator.produce { Letter::Snowflake.generate_at(time += 1.second, sequence: 0) }
  end

  # application/activity+json は parsed_body が解釈しない
  def json_body
    JSON.parse(response.body) # rubocop:disable Rails/ResponseParsedBody
  end

  # 投稿への返信。呼んだ順に、idが新しくなる
  def reply(actor: owner, **attrs)
    traits = actor.local? ? [] : [:remote]
    create(:activity_pub_object, *traits, actor: actor, in_reply_to_ap_id: post_object.ap_id, id: reply_ids.next, **attrs)
  end

  # 投稿の文書(外から取得できるもの)が名乗っている replies
  def advertised_replies
    get URI(post_object.ap_id).path, headers: { 'Accept' => 'application/activity+json' }
    json_body.fetch('replies')
  end

  def get_collection(url)
    get URI(url).request_uri
    expect(response).to have_http_status(:ok)
    json_body
  end

  # 他サーバと同じく、投稿の文書に埋め込まれた最初のページから next をたどって、ページを順に集める
  def walk_pages(limit: 10)
    pages = [advertised_replies.fetch('first')]
    pages << get_collection(pages.last['next']) while pages.last['next'] && pages.size < limit
    pages
  end

  describe 'the post document' do
    it 'names a replies collection with an id and embeds a first page of the own replies' do
      first = reply
      second = reply(visibility: 'unlisted')
      reply(visibility: 'private')
      reply(actor: kana)

      replies = advertised_replies

      expect(replies).to include('id' => collection_id, 'type' => 'Collection', 'totalItems' => 3)
      expect(replies['first']).to eq(
        'type' => 'CollectionPage',
        'partOf' => collection_id,
        'items' => [first.ap_id, second.ap_id],
        'next' => "#{collection_id}?min_id=#{second.id}&page=true"
      )
    end

    it 'points to the replies of other people when the author has not replied' do
      reply(actor: kana)

      expect(advertised_replies['first']).to include(
        'items' => [],
        'next' => "#{collection_id}?only_other_accounts=true&page=true"
      )
    end

    it 'keeps the count-only replies for a post of another server' do
      remote_post = create(:activity_pub_object, :remote, actor: kana, replies_count: 2)

      expect(remote_post.to_activitypub['replies']).to eq('type' => 'Collection', 'totalItems' => 2)
    end
  end

  describe 'GET the collection' do
    it 'serves the collection the post names, cacheable by anyone, with the first page of the own replies' do
      own = reply
      reply(actor: kana)

      get URI(advertised_replies['id']).request_uri

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq('application/activity+json')
      expect(response.headers['Cache-Control'].split(', ')).to contain_exactly('max-age=0', 'public')
      expect(response.headers['Set-Cookie']).to be_blank
      expect(json_body).to include('@context', 'id' => collection_id, 'type' => 'Collection')
      expect(json_body['first']).to eq(
        'id' => "#{collection_id}?page=true",
        'type' => 'CollectionPage',
        'partOf' => collection_id,
        'items' => [own.ap_id],
        'next' => "#{collection_id}?only_other_accounts=true&page=true"
      )
    end

    it 'serves a page on its own when asked with page=true' do
      remote_reply = reply(actor: kana)

      page = get_collection("#{collection_id}?only_other_accounts=true&page=true")

      expect(page).to include(
        '@context',
        'id' => "#{collection_id}?only_other_accounts=true&page=true",
        'type' => 'CollectionPage',
        'partOf' => collection_id,
        'items' => [remote_reply.ap_id]
      )
      expect(page).not_to have_key('next')
    end

    it 'continues the own replies on the next page when a page is full' do
      stub_const('RepliesCollectionSerializer::PAGE_SIZE', 2)
      own = Array.new(3) { reply }

      first_page = get_collection(collection_id)['first']
      second_page = get_collection(first_page['next'])

      expect(first_page).to include(
        'items' => own.first(2).map(&:ap_id),
        'next' => "#{collection_id}?min_id=#{own[1].id}&only_other_accounts=false&page=true"
      )
      expect(second_page).to include(
        'id' => first_page['next'],
        'items' => [own[2].ap_id],
        'next' => "#{collection_id}?only_other_accounts=true&page=true"
      )
    end

    it 'lists every public reply once when the pages are followed: the own replies first, then the others, oldest first' do
      stub_const('RepliesCollectionSerializer::PAGE_SIZE', 2)
      mio = create(:actor, :remote, username: 'mio')
      others = [reply(actor: kana), reply(actor: mio)]
      own = Array.new(6) { reply }
      others << reply(actor: kana, visibility: 'unlisted')

      pages = walk_pages

      expect(pages.first['items']).to eq(own.first(5).map(&:ap_id))
      expect(pages.flat_map { |page| page['items'] }).to eq((own + others).map(&:ap_id))
      expect(pages.last).not_to have_key('next')
    end

    it 'leaves out followers-only and direct replies' do
      reply(visibility: 'private')
      reply(visibility: 'direct')
      reply(actor: kana, visibility: 'private')
      reply(actor: kana, visibility: 'direct')
      public_reply = reply(actor: kana)

      expect(walk_pages.flat_map { |page| page['items'] }).to eq([public_reply.ap_id])
    end

    it 'leaves out replies of blocked, domain-blocked and suspended accounts' do
      blocked = create(:actor, :remote, username: 'blocked')
      create(:block, actor: owner, target_actor: blocked)
      create(:domain_block, actor: owner, domain: 'blocked.example')
      on_blocked_domain = create(:actor, :remote, username: 'nagi', domain: 'blocked.example')
      on_blocked_host = create(:actor, :remote, username: 'sora', domain: 'handle.example', server_host: 'blocked.example')
      suspended = create(:actor, :remote, username: 'suspended', suspended: true)
      [blocked, on_blocked_domain, on_blocked_host, suspended].each { |actor| reply(actor: actor) }
      kept = reply(actor: kana)

      expect(walk_pages.flat_map { |page| page['items'] }).to eq([kept.ap_id])
    end

    it 'does not run more queries when there are more replies' do
      count_queries = lambda do |url|
        count = 0
        counter = ->(*, payload) { count += 1 unless payload[:name] == 'SCHEMA' || payload[:cached] }
        ActiveSupport::Notifications.subscribed(counter, 'sql.active_record') { get_collection(url) }
        count
      end
      urls = [collection_id, "#{collection_id}?only_other_accounts=true&page=true"]
      reply
      reply(actor: kana)
      urls.each { |url| get_collection(url) }
      before = urls.map { |url| count_queries.call(url) }
      3.times { reply && reply(actor: kana) }

      expect(urls.map { |url| count_queries.call(url) }).to eq(before)
    end

    it 'does not reveal the replies of a non-public post' do
      private_post = create(:activity_pub_object, :private, actor: owner)
      create(:activity_pub_object, actor: owner, in_reply_to_ap_id: private_post.ap_id)

      get "/users/owner/posts/#{post_object.id}/replies"
      expect(response).to have_http_status(:ok)

      get "/users/owner/posts/#{private_post.id}/replies"
      expect(response).to have_http_status(:not_found)
    end

    it 'does not serve the replies under another user name' do
      other = create(:actor)

      get "/users/owner/posts/#{post_object.id}/replies"
      expect(response).to have_http_status(:ok)

      get "/users/#{other.username}/posts/#{post_object.id}/replies"
      expect(response).to have_http_status(:not_found)
    end
  end
end
