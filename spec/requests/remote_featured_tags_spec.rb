# frozen_string_literal: true

require 'rails_helper'

# 他サーバのアカウントの注目のハッシュタグ。アカウントの文書を受け取るたびに featuredTags のコレクションを取り直し、
# GET /api/v1/accounts/:id/featured_tags で返す(MastodonのFetchFeaturedTagsCollectionServiceと同じ)。
# featured への Add・Remove の Hashtag にも従う
RSpec.describe 'Featured tags of accounts on other servers', type: :request do
  include ActiveJob::TestHelper

  let(:me) { create(:actor) }
  let(:auth) { bearer_headers_for(me, scopes: 'read') }
  let(:uri) { 'https://tea.example/users/mio' }
  let(:tags_url) { "#{uri}/collections/tags" }
  let!(:account) do
    create(:actor, :remote, ap_id: uri, username: 'mio', domain: 'tea.example', inbox_url: "#{uri}/inbox",
                            featured_url: "#{uri}/collections/featured")
  end
  let(:signature_headers) do
    { 'Content-Type' => 'application/activity+json',
      'Signature' => %(keyId="#{uri}#main-key",algorithm="rsa-sha256",headers="(request-target) host date",signature="x") }
  end

  before do
    allow(HttpSignatureVerifier).to receive(:new).and_return(instance_double(HttpSignatureVerifier, verify!: true))
    # 相手のサーバへは取りに行かない(取りに行く文書は、例ごとに用意する)
    allow(ActivityPubHttpClient).to receive_messages(fetch_object: nil, fetch_verified: nil)
  end

  def hashtag(name)
    { 'type' => 'Hashtag', 'href' => "https://tea.example/tags/#{name.downcase}", 'name' => "##{name}" }
  end

  def serve(url, document)
    allow(ActivityPubHttpClient).to receive(:fetch_object).with(url).and_return(document)
  end

  def serve_tags(*names)
    serve(tags_url, { 'id' => tags_url, 'type' => 'Collection', 'totalItems' => names.size,
                      'items' => names.map { |name| hashtag(name) } })
  end

  def featured_names
    get "/api/v1/accounts/#{account.id}/featured_tags", headers: auth
    expect(response).to have_http_status(:ok)
    response.parsed_body.pluck('name')
  end

  def deliver(activity)
    post '/inbox', params: activity.merge('@context' => 'https://www.w3.org/ns/activitystreams', 'actor' => uri,
                                          'id' => "#{uri}#activities/#{SecureRandom.hex(4)}").to_json,
                   headers: signature_headers
    expect(response).to have_http_status(:accepted)
  end

  def sync(collection = tags_url)
    FetchFeaturedTagsJob.perform_now(account.id, collection)
  end

  it 'takes them from the collection named in the profile it receives' do
    serve_tags('Tea', 'matcha')
    document = { 'id' => uri, 'type' => 'Person', 'preferredUsername' => 'mio', 'inbox' => "#{uri}/inbox",
                 'outbox' => "#{uri}/outbox", 'featuredTags' => tags_url,
                 'publicKey' => { 'id' => "#{uri}#main-key", 'owner' => uri, 'publicKeyPem' => account.public_key } }

    perform_enqueued_jobs(only: FetchFeaturedTagsJob) { deliver('type' => 'Update', 'object' => document) }

    expect(featured_names).to contain_exactly('Tea', 'matcha')
  end

  it 'counts the posts of the account that it has with the tag, including ones received later' do
    tag = Tag.find_or_create_by_display_name('tea')
    tag_post = lambda do
      ObjectTag.create!(object: create(:activity_pub_object, :note, actor: account, local: false,
                                                                    ap_id: "#{uri}/statuses/#{SecureRandom.hex(4)}"),
                        tag: tag)
    end
    tag_post.call
    serve_tags('tea')

    sync
    tag_post.call

    get "/api/v1/accounts/#{account.id}/featured_tags", headers: auth
    expect(response.parsed_body.first).to include('name' => 'tea', 'statuses_count' => '2')
  end

  it 'removes the ones the collection no longer lists, and keeps the rest' do
    serve_tags('Tea', 'matcha')
    sync
    serve_tags('matcha', 'Sencha')

    sync

    expect(featured_names).to contain_exactly('matcha', 'Sencha')
  end

  it 'keeps them when the collection cannot be fetched' do
    serve_tags('Tea')
    sync
    serve(tags_url, nil)

    sync

    expect(featured_names).to eq(['Tea'])
  end

  it 'follows the pages of the collection, including an embedded first page' do
    second_page = "#{tags_url}?page=2"
    serve(second_page, { 'id' => second_page, 'type' => 'CollectionPage', 'items' => [hashtag('Sencha')] })
    serve(tags_url, { 'id' => tags_url, 'type' => 'Collection',
                      'first' => { 'type' => 'CollectionPage', 'items' => [hashtag('Tea')], 'next' => second_page } })

    sync

    expect(featured_names).to contain_exactly('Tea', 'Sencha')
  end

  # 埋め込まれたコレクションは id から取る。中身をジョブに渡さないので、どんなキーがあってもプロフィールの更新は止まらない
  it 'takes them from the id of a collection embedded in the profile' do
    serve_tags('Tea')
    embedded = { 'id' => tags_url, 'type' => 'Collection', '_aj_globalid' => 'gid://letter/Actor/1', 'items' => [] }
    document = { 'id' => uri, 'type' => 'Person', 'preferredUsername' => 'mio', 'name' => 'Mio', 'inbox' => "#{uri}/inbox",
                 'outbox' => "#{uri}/outbox", 'featuredTags' => embedded,
                 'publicKey' => { 'id' => "#{uri}#main-key", 'owner' => uri, 'publicKeyPem' => account.public_key } }

    perform_enqueued_jobs(only: FetchFeaturedTagsJob) { deliver('type' => 'Update', 'object' => document) }

    expect(account.reload.display_name).to eq('Mio')
    expect(featured_names).to eq(['Tea'])
  end

  it 'keeps as many as an account of this server can feature' do
    stub_const('FeaturedTag::LIMIT', 2)
    serve_tags('Tea', 'matcha', 'Sencha')

    sync

    expect(featured_names).to contain_exactly('Tea', 'matcha')
  end

  it 'does not fetch a collection on another server' do
    other = 'https://elsewhere.example/collections/tags'
    serve(other, { 'id' => other, 'type' => 'Collection', 'items' => [hashtag('Tea')] })

    sync(other)

    expect(featured_names).to eq([])
  end

  describe 'Add and Remove' do
    let(:featured) { "#{uri}/collections/featured" }

    it 'adds and removes a Hashtag sent to the featured collection' do
      deliver('type' => 'Add', 'object' => hashtag('Tea'), 'target' => featured)
      expect(featured_names).to eq(['Tea'])

      deliver('type' => 'Remove', 'object' => hashtag('tea'), 'target' => featured)
      expect(featured_names).to eq([])
    end

    it 'ignores a Hashtag added to another collection' do
      deliver('type' => 'Add', 'object' => hashtag('Tea'), 'target' => "#{uri}/collections/other")

      expect(featured_names).to eq([])
    end

    it 'does not add more than an account of this server can feature' do
      stub_const('FeaturedTag::LIMIT', 1)
      deliver('type' => 'Add', 'object' => hashtag('Tea'), 'target' => featured)
      deliver('type' => 'Add', 'object' => hashtag('matcha'), 'target' => featured)

      expect(featured_names).to eq(['Tea'])
    end
  end
end
