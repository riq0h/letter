# frozen_string_literal: true

require 'rails_helper'

# フォローしていない既知のアカウントも、ユーザ名・表示名の途中の文字で探せる
RSpec.describe 'Searching accounts by a part of the name', type: :request do
  let(:user) { create(:actor, username: 'owner', display_name: 'Owner') }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Test App', redirect_uri: 'https://localhost', confidential: false)
  end
  let(:access_token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application,
                                    scopes: 'read', expires_in: 2.hours)
  end
  let(:auth) { { 'Authorization' => "Bearer #{access_token.token}" } }

  def remote(username, display_name, domain: 'remote.example', **attrs)
    create(:actor, :remote, username: username, domain: domain, display_name: display_name,
                            ap_id: "https://#{domain}/users/#{username}", **attrs)
  end

  def follow(target)
    create(:follow, actor: user, target_actor: target, accepted: true)
  end

  def search(query, **params)
    get '/api/v1/accounts/search', params: { q: query, **params }, headers: auth
    expect(response).to have_http_status(:ok)
    response.parsed_body.pluck('acct')
  end

  describe 'accounts that are not followed' do
    before do
      remote('yamada', '山田太郎')
      remote('suzuki', '鈴木花子')
    end

    it 'finds a Japanese display name by two characters in the middle' do
      expect(search('太郎')).to eq(['yamada@remote.example'])
    end

    it 'finds a Japanese display name by a single character' do
      expect(search('郎')).to eq(['yamada@remote.example'])
    end

    it 'finds a Japanese display name by three or more characters in the middle' do
      expect(search('田太郎')).to eq(['yamada@remote.example'])
      expect(search('山田太郎')).to eq(['yamada@remote.example'])
    end

    it 'finds a username by letters in the middle, ignoring case' do
      expect(search('MAD')).to eq(['yamada@remote.example'])
      expect(search('zu')).to eq(['suzuki@remote.example'])
    end

    it 'finds nothing for letters no name contains' do
      expect(search('次郎')).to be_empty
      expect(search('三太郎')).to be_empty
    end

    it 'returns the accounts through the search API in the same form' do
      get '/api/v2/search', params: { q: '太郎', type: 'accounts' }, headers: auth

      body = response.parsed_body
      expect(body['accounts'].pluck('acct')).to eq(['yamada@remote.example'])
      expect(body['accounts'].first).to include('id', 'username' => 'yamada', 'display_name' => '山田太郎')
      expect(body).to include('statuses' => [], 'hashtags' => [])
    end
  end

  describe 'a display name with spaces and symbols' do
    before do
      remote('hana', 'Hana "the cat" 100%')
      remote('hanb', 'Hana the cat 1000')
    end

    it 'matches a phrase with a space' do
      expect(search('the cat')).to contain_exactly('hana@remote.example', 'hanb@remote.example')
    end

    it 'treats quotes and wildcards as plain characters' do
      expect(search('"the cat"')).to eq(['hana@remote.example'])
      expect(search('100%')).to eq(['hana@remote.example'])
      expect(search('0%')).to eq(['hana@remote.example'])
      expect(search('h_')).to be_empty
    end
  end

  describe 'ordering' do
    it 'puts followed accounts first, then names that begin with the word, then the others' do
      remote('user1', '大阪太郎')
      remote('user2', '太郎丸')
      remote('user3', '東京の太郎さん')
      follow(remote('user4', '京都太郎'))

      expect(search('太郎')).to eq(%w[user4 user2 user1 user3].map { |name| "#{name}@remote.example" })
    end

    it 'puts the exact username and the usernames that begin with the word before the others' do
      remote('momotaro', 'Someone')
      remote('taroimo', 'Someone')
      remote('taro', 'Someone', domain: 'far.example')

      expect(search('taro')).to eq(%w[taro@far.example taroimo@remote.example momotaro@remote.example])
      expect(search('taro@far.example')).to eq(['taro@far.example'])
    end
  end

  describe 'limit and offset' do
    before { %w[a b c d e].each { |suffix| remote("user#{suffix}", "港の太郎#{suffix}") } }

    it 'pages through the matches without repeating or skipping' do
      first = search('の太郎', limit: 2)
      second = search('の太郎', limit: 2, offset: 2)
      third = search('の太郎', limit: 2, offset: 4)

      expect(first + second + third).to eq(%w[usera userb userc userd usere].map { |name| "#{name}@remote.example" })
    end

    it 'pages through the matches of a short word' do
      expect(search('太郎', limit: 3).size).to eq(3)
      expect(search('太郎', limit: 3, offset: 3)).to eq(['userd@remote.example', 'usere@remote.example'])
    end
  end

  describe 'accounts that changed after they became known' do
    let!(:account) { remote('yamada', '山田太郎') }

    it 'follows a changed display name' do
      account.update!(display_name: '海野次郎丸')

      expect(search('太郎')).to be_empty
      expect(search('山田太')).to be_empty
      expect(search('次郎')).to eq(['yamada@remote.example'])
      expect(search('野次郎')).to eq(['yamada@remote.example'])
    end

    it 'finds an account whose display name was removed by its username only' do
      account.update!(display_name: nil)

      expect(search('太郎')).to be_empty
      expect(search('amad')).to eq(['yamada@remote.example'])
    end

    it 'leaves out a suspended account and brings it back when the suspension ends' do
      account.update!(suspended: true)
      expect(search('太郎')).to be_empty
      expect(search('田太郎')).to be_empty

      account.update!(suspended: false)
      expect(search('太郎')).to eq(['yamada@remote.example'])
      expect(search('田太郎')).to eq(['yamada@remote.example'])
    end

    it 'leaves out a deleted account' do
      account.destroy!

      expect(search('太郎')).to be_empty
      expect(search('田太郎')).to be_empty
    end
  end

  it 'returns only followed accounts when following is set' do
    remote('user1', '大阪太郎')
    follow(remote('user2', '京都太郎'))

    expect(search('太郎', following: true)).to eq(['user2@remote.example'])
  end
end
