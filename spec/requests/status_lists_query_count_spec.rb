# frozen_string_literal: true

require 'rails_helper'

# 投稿を返すAPIの一覧は、作者のアバター・ヘッダーと添付のファイル・サムネイルの記録までまとめて読む。
# 投稿や添付が増えても、問い合わせの数は増えない
RSpec.describe 'Status lists query count', type: :request do
  let(:user) { create(:actor) }
  let(:auth) do
    application = Doorkeeper::Application.create!(name: 'Test App', redirect_uri: 'https://localhost', confidential: false)
    access_token = Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application,
                                                   scopes: 'read', expires_in: 2.hours)
    { 'Authorization' => "Bearer #{access_token.token}" }
  end
  let(:author) { create(:actor, :remote, domain: 'author.example') }

  # 添付が2つ付いた、他サーバの投稿。作者を渡さなければ、投稿ごとに別の人
  def post_with_media(actor = create(:actor, :remote, domain: 'others.example'))
    status = create(:activity_pub_object, :note, :remote, actor: actor)
    create_list(:media_attachment, 2, actor: actor, object: status)
    status
  end

  def queries_for(path, params = {})
    count = 0
    counter = ->(*, payload) { count += 1 unless payload[:name] == 'SCHEMA' || payload[:cached] }
    ActiveSupport::Notifications.subscribed(counter, 'sql.active_record') { get path, params: params, headers: auth }
    expect(response).to have_http_status(:ok)
    count
  end

  # 同じ要求を、項目を足す前と後で比べる。1回目は、最初の要求だけで読むもの(トークンなど)を除くために捨てる
  def expect_same_queries(path, params = {}, add:)
    queries_for(path, params)
    before = queries_for(path, params)
    add.call

    expect(queries_for(path, params)).to eq(before)
  end

  describe 'GET /api/v1/accounts/:id/statuses' do
    def boost_by(actor)
      Reblog.create!(actor: actor, object: post_with_media)
    end

    it 'reads the posts, the pins and the boosts of an account with the same number of queries however many there are' do
      2.times { post_with_media(author) }
      create(:pinned_status, actor: author, object: post_with_media(author))
      boost_by(author)

      expect_same_queries("/api/v1/accounts/#{author.id}/statuses", add: lambda {
        3.times { post_with_media(author) }
        create(:pinned_status, actor: author, object: post_with_media(author), position: 1)
        2.times { boost_by(author) }
      })
    end

    it 'marks the posts the account pinned, and only those' do
      pinned = post_with_media(author)
      other = post_with_media(author)
      create(:pinned_status, actor: author, object: pinned)
      # ほかの人が固定していても、この人の固定ではない
      create(:pinned_status, actor: create(:actor, :remote), object: other)

      get "/api/v1/accounts/#{author.id}/statuses", headers: auth

      expect(response.parsed_body.to_h { |status| [status['id'], status['pinned']] })
        .to eq(other.id.to_s => false, pinned.id.to_s => true)
    end

    it 'reads the pinned posts with the same number of queries however many there are' do
      create(:pinned_status, actor: author, object: post_with_media(author))

      expect_same_queries("/api/v1/accounts/#{author.id}/statuses", { pinned: 'true' }, add: lambda {
        (1..3).each { |position| create(:pinned_status, actor: author, object: post_with_media(author), position: position) }
      })
      expect(response.parsed_body.pluck('pinned')).to all(be(true))
    end
  end

  describe 'GET /api/v1/favourites' do
    it 'reads the favourites with the same number of queries however many there are' do
      2.times { create(:favourite, actor: user, object: post_with_media) }

      expect_same_queries('/api/v1/favourites', add: -> { 3.times { create(:favourite, actor: user, object: post_with_media) } })
    end
  end

  describe 'GET /api/v1/bookmarks' do
    it 'reads the bookmarks with the same number of queries however many there are' do
      2.times { create(:bookmark, actor: user, object: post_with_media) }

      expect_same_queries('/api/v1/bookmarks', add: -> { 3.times { create(:bookmark, actor: user, object: post_with_media) } })
    end
  end

  describe 'GET /api/v1/statuses' do
    it 'reads the requested posts with the same number of queries however many there are' do
      ids = Array.new(2) { post_with_media.id }

      expect_same_queries('/api/v1/statuses', { id: ids }, add: -> { 3.times { ids << post_with_media.id } })
    end
  end

  describe 'GET /api/v1/statuses/:id' do
    it 'reads a post with the same number of queries however many attachments it has' do
      status = post_with_media(author)

      expect_same_queries("/api/v1/statuses/#{status.id}", add: lambda {
        create_list(:media_attachment, 2, actor: author, object: status)
      })
    end
  end

  describe 'GET /api/v2/search' do
    def searchable_post
      status = create(:activity_pub_object, :note, actor: user, content: 'Searchable words')
      create_list(:media_attachment, 2, actor: user, object: status)
    end

    it 'reads the posts found with the same number of queries however many there are' do
      2.times { searchable_post }

      expect_same_queries('/api/v2/search', { q: 'Searchable', type: 'statuses' }, add: -> { 3.times { searchable_post } })
    end
  end
end
