# frozen_string_literal: true

require 'rails_helper'

# 検索結果の投稿とアカウントは、タイムラインと同じ形で返す
# (MastodonのREST::SearchSerializerは、投稿もアカウントも通常のシリアライザで返す)
RSpec.describe 'Search result serialization', type: :request do
  let(:owner) { create(:actor, username: 'owner') }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Test App', redirect_uri: 'https://localhost', confidential: false)
  end
  let(:access_token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: owner.id, application: application,
                                    scopes: 'read', expires_in: 2.hours)
  end
  let(:auth) { { 'Authorization' => "Bearer #{access_token.token}" } }

  def search(params)
    get '/api/v2/search', params: params, headers: auth
    expect(response).to have_http_status(:ok)
    response.parsed_body
  end

  describe 'a post of the user found by the full text search' do
    let!(:thread_start) { create(:activity_pub_object, :note, actor: owner, content: 'The start of a thread') }
    let!(:status) do
      create(:activity_pub_object, :note, actor: owner, content: 'Searchable words in a reply', language: 'en',
                                          in_reply_to_ap_id: thread_start.ap_id)
    end

    before do
      create(:favourite, actor: owner, object: status)
      create(:bookmark, actor: owner, object: status)
      create(:pinned_status, actor: owner, object: status)
      status.tags << Tag.find_or_create_by_display_name('cats')
      status.update_columns(favourites_count: 3, reblogs_count: 2, replies_count: 1)
    end

    it 'shows the counts, the state for the user and the thread like the timelines' do
      found = search(q: 'Searchable', type: 'statuses')['statuses']

      expect(found.pluck('id')).to eq([status.id.to_s])
      expect(found.first).to include(
        'favourites_count' => 3, 'reblogs_count' => 2, 'replies_count' => 1,
        'favourited' => true, 'bookmarked' => true, 'pinned' => true, 'reblogged' => false,
        'in_reply_to_id' => thread_start.id.to_s, 'in_reply_to_account_id' => owner.id.to_s,
        'language' => 'en', 'quote' => nil
      )
      expect(found.first['tags'].pluck('name')).to eq(['cats'])
      expect(found.first.keys).to include('edited_at', 'quotes_count', 'quote_approval', 'card')
    end
  end

  describe 'a post of another server' do
    let(:author) do
      create(:actor, :remote, domain: 'author.example', display_name: 'Author :author_face:',
                              fields: [{ name: 'site', value: 'https://author.example/' }].to_json)
    end
    let(:status) do
      create(:activity_pub_object, :note, :remote, actor: author, content: '<p>hello :post_mark:</p>',
                                                   summary: 'spoiler :cw_mark:')
    end

    before do
      %w[author_face post_mark cw_mark].each { |code| create(:custom_emoji, :remote, shortcode: code, domain: 'author.example') }
      status.mentions.create!(actor: owner)
      create(:favourite, actor: owner, object: status)
      # 投稿のURLで検索して取り込んだ結果(相手のサーバへは問い合わせない)
      allow(SearchInteractor).to receive(:search)
        .and_return(SearchInteractor::Result.new(success: true, results: { accounts: [author], statuses: [status], hashtags: [] }))
    end

    it 'shows the state for the user, the mentions and the emojis of the post' do
      found = search(q: status.ap_id, resolve: 'true')['statuses'].first

      expect(found['favourited']).to be(true)
      expect(found['mentions'].pluck('id')).to eq([owner.id.to_s])
      expect(found['emojis'].pluck('shortcode')).to contain_exactly('post_mark', 'cw_mark')
      expect(found['account']['emojis'].pluck('shortcode')).to eq(['author_face'])
    end

    it 'shows the emojis and the fields of the account' do
      account = search(q: status.ap_id, resolve: 'true')['accounts'].first

      expect(account['emojis'].pluck('shortcode')).to eq(['author_face'])
      expect(account['fields'].pluck('name')).to eq(['site'])
    end
  end
end
