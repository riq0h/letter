# frozen_string_literal: true

require 'rails_helper'

# タグの一覧(トレンド・フォロー中のタグ・検索)は、各タグの7日分の利用をまとめて読む。
# 件数の指定は1以上に収め、負の数で上限が外れない
RSpec.describe 'Tag lists history preloading', type: :request do
  let(:user) { create(:actor, admin: true) }
  let(:auth) { auth_for('read') }

  def auth_for(scopes)
    application = Doorkeeper::Application.create!(name: 'Test App', redirect_uri: 'https://localhost', confidential: false)
    access_token = Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application,
                                                   scopes: scopes, expires_in: 2.hours)
    { 'Authorization' => "Bearer #{access_token.token}" }
  end

  # 他サーバの投稿で今日使われたタグ(トレンドに載り、今日の利用の記録ができる)
  def used_tag(name)
    tag = create(:tag, name: name)
    create(:object_tag, tag: tag, object: create(:activity_pub_object, :remote, actor: create(:actor, :remote)))
    tag
  end

  def queries_for(path, params = {})
    count = 0
    counter = ->(*, payload) { count += 1 unless payload[:name] == 'SCHEMA' || payload[:cached] }
    ActiveSupport::Notifications.subscribed(counter, 'sql.active_record') { get path, params: params, headers: auth }
    expect(response).to have_http_status(:ok)
    count
  end

  def expect_same_queries(path, params = {}, add:)
    queries_for(path, params)
    before = queries_for(path, params)
    add.call

    expect(queries_for(path, params)).to eq(before)
  end

  describe 'GET /api/v1/trends/tags' do
    # トレンドの集計はふだん毎時のジョブがキャッシュに書いておく。テストではキャッシュが空なので、要求の中で毎回集計する
    it 'reads the histories of the trending tags at once' do
      %w[cats dogs].each { |name| used_tag(name) }

      expect_same_queries('/api/v1/trends/tags', add: -> { %w[birds fish frogs].each { |name| used_tag(name) } })
      expect(response.parsed_body.size).to eq(5)
    end

    it 'returns the uses and the accounts of each day' do
      used_tag('cats')

      get '/api/v1/trends/tags', headers: auth

      history = response.parsed_body.first['history']
      expect(history.size).to eq(7)
      expect(history.first).to include('day' => Date.current.to_time.to_i.to_s, 'uses' => '1', 'accounts' => '1')
      expect(history.drop(1).pluck('uses')).to all(eq('0'))
    end
  end

  describe 'GET /api/v1/followed_tags' do
    def follow_tags(*names)
      names.each { |name| FollowedTag.create!(actor: user, tag: used_tag(name)) }
    end

    it 'reads the histories of the followed tags at once' do
      follow_tags('cats', 'dogs')

      expect_same_queries('/api/v1/followed_tags', add: -> { follow_tags('birds', 'fish', 'frogs') })
    end

    it 'returns the history of every followed tag, with zeros for the days it was not used' do
      follow_tags('cats')
      FollowedTag.create!(actor: user, tag: create(:tag, name: 'quiet'))

      get '/api/v1/followed_tags', headers: auth

      histories = response.parsed_body.to_h { |tag| [tag['name'], tag['history']] }
      expect(histories['cats'].first).to include('uses' => '1', 'accounts' => '1')
      expect(histories['quiet'].pluck('uses')).to eq(%w[0] * 7)
      expect(response.parsed_body.pluck('following')).to eq([true, true])
    end

    it 'returns at least one tag and never every tag for a negative limit, and links to the next page' do
      follow_tags('cats', 'dogs', 'birds')

      get '/api/v1/followed_tags', params: { limit: -1 }, headers: auth

      expect(response.parsed_body.pluck('name')).to eq(['birds'])
      expect(response.headers['Link']).to include('rel="next"')

      get '/api/v1/followed_tags', params: { limit: 2, max_id: FollowedTag.find_by(tag: Tag.find_by(name: 'dogs')).id },
                                   headers: auth

      expect(response.parsed_body.pluck('name')).to eq(['cats'])
    end
  end

  describe 'GET /api/v2/search with hashtags' do
    it 'reads the histories of the tags found at once' do
      %w[cats1 cats2].each { |name| used_tag(name) }

      expect_same_queries('/api/v2/search', { q: 'cats', type: 'hashtags' },
                          add: -> { %w[cats3 cats4 cats5].each { |name| used_tag(name) } })
      expect(response.parsed_body['hashtags'].size).to eq(5)
    end
  end

  describe 'GET /api/v1/admin/accounts' do
    it 'returns at least one account and never every account for a negative limit' do
      create_list(:actor, 3, :remote)

      get '/api/v1/admin/accounts', params: { limit: -1 }, headers: auth_for('admin:read')

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.size).to eq(1)
    end
  end
end
