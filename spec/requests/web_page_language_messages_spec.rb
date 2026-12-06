# frozen_string_literal: true

require 'rails_helper'

# 画面の言語は Accept-Language を q値の順に見て選び、リクエストの間だけ使う。設定画面と認可画面の文言は
# 日本語・英語のどちらでも出す(絵文字の管理画面の操作の結果も出す)
RSpec.describe 'Web page language and messages', type: :request do
  let(:user) { create(:actor, password: 'correct-horse-battery') }

  def log_in
    post '/login', params: { username: user.username, password: 'correct-horse-battery' }
  end

  describe 'the language of the pages' do
    before { log_in }

    def save_settings(accept_language)
      patch '/config', params: { config: { instance_name: 'letter' } }, headers: { 'Accept-Language' => accept_language }
      follow_redirect!(headers: { 'Accept-Language' => accept_language })
      response.body
    end

    it 'shows the messages of the settings page to an English browser' do
      body = save_settings('en-US,en;q=0.9')

      expect(body).to include('Settings updated successfully')
      expect(body).not_to include('Translation missing')
    end

    it 'chooses Japanese when it is the most preferred language this server has' do
      expect(save_settings('zh-TW,zh;q=0.9,ja;q=0.8,en;q=0.5')).to include('設定を更新しました')
    end

    it 'does not keep the language of a page for the next request on the same thread' do
      get '/config', headers: { 'Accept-Language' => 'ja' }

      expect(I18n.locale).to eq(I18n.default_locale)
    end

    it 'shows the result of an operation on the custom emoji page' do
      post '/config/custom_emojis/bulk_action', params: { action_type: 'enable' }, headers: { 'Accept-Language' => 'ja' }
      follow_redirect!(headers: { 'Accept-Language' => 'ja' })

      expect(response.body).to include('絵文字を選択してください')
    end
  end

  describe 'the scopes on the authorization page' do
    let(:application) do
      Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback', scopes: 'read profile',
                                      confidential: false)
    end

    def authorization_page(accept_language)
      log_in
      get '/oauth/authorize', params: { client_id: application.uid, redirect_uri: application.redirect_uri,
                                        response_type: 'code', scope: 'read profile' },
                              headers: { 'Accept-Language' => accept_language }
      response.body
    end

    it 'describes the scopes in English to an English browser' do
      body = authorization_page('en')

      expect(body).to include('read all your account&#39;s data', 'read only your account&#39;s profile information')
      expect(body).not_to include('translation_missing')
    end

    it 'describes every scope in Japanese to a Japanese browser' do
      body = authorization_page('ja')

      expect(body).to include('アカウント情報と投稿の読み取り', 'プロフィールの読み取りだけ')
      expect(body).not_to include('translation_missing')
    end
  end

  it 'marks the pages as Japanese' do
    get '/'

    expect(response.body).to include('<html lang="ja">')
  end
end
