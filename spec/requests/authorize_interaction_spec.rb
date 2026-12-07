# frozen_string_literal: true

require 'rails_helper'

# 他サーバのページの「フォロー」「ブースト」などから、投稿・アカウントを自分のクライアントで開く口
# (/authorize_interaction と、そこを指すWebFingerのテンプレート)
RSpec.describe 'Opening a remote post or account in the client', type: :request do
  let(:base_url) { Rails.application.config.activitypub.base_url }
  let(:domain) { Rails.application.config.activitypub.domain }

  def open_in_client(uri)
    get '/authorize_interaction', params: { uri: uri }
  end

  it 'sends a visitor who is not logged in to Phanpy, opened on the given URL' do
    open_in_client('https://remote.example/users/alice/statuses/123')

    expect(response).to have_http_status(:found)
    expect(response.headers['Location']).to eq('https://phanpy.social/#/https://remote.example/users/alice/statuses/123')
  end

  it 'uses the client URL saved in the settings, whether or not it ends with a slash' do
    { 'https://phanpy.example' => 'https://phanpy.example/#/https://remote.example/@alice',
      'https://apps.example/phanpy/' => 'https://apps.example/phanpy/#/https://remote.example/@alice' }.each do |client, location|
      InstanceConfig.set('interaction_client_url', client)
      open_in_client('https://remote.example/@alice')

      expect(response.headers['Location']).to eq(location)
    end
  end

  it 'opens only http(s) URLs, and always inside the client' do
    open_in_client('https://remote.example/@alice')
    expect(response).to have_http_status(:found)

    ['', 'javascript:alert(1)', 'data:text/html,hello', 'ftp://remote.example/file', '//evil.example/@alice',
     'alice', 'alice@', '@alice@evil.example/path', 'alice@evil.example&type=x#/y', 'https://',
     'https:remote.example'].each do |uri|
      open_in_client(uri)

      expect(response).to have_http_status(:not_found), uri
      expect(response.headers['Location']).to be_nil, uri
    end

    get '/authorize_interaction'
    expect(response).to have_http_status(:not_found)

    get '/authorize_interaction', params: { uri: ['https://remote.example/@alice'] }
    expect(response).to have_http_status(:not_found)
  end

  it 'opens a URL with a query through the client search, which keeps the query' do
    open_in_client('https://blog.example/?p=123')

    expect(response.headers['Location']).to eq('https://phanpy.social/#/search?q=https%3A%2F%2Fblog.example%2F%3Fp%3D123')
  end

  it 'opens a user@domain handle, given as uri or acct, through the client account search' do
    location = 'https://phanpy.social/#/search?q=%40alice%40blog.example&type=accounts'

    ['alice@blog.example', '@alice@blog.example', 'acct:alice@blog.example'].each do |handle|
      open_in_client(handle)
      expect(response.headers['Location']).to eq(location), handle
    end

    get '/authorize_interaction', params: { acct: 'acct:alice@blog.example' }
    expect(response.headers['Location']).to eq(location)
  end

  it 'keeps the redirect on the client host whatever the URL contains' do
    ['https://evil.example/#/https://other.example/@bob', 'https://evil.example/?next=https://phanpy.social/#/x',
     'https://user:secret@evil.example/@alice', 'https://remote.example/@アリス/1 2',
     "https://remote.example/\r\nX-Injected: 1"].each do |uri|
      open_in_client(uri)

      location = response.headers['Location']
      expect(location).to start_with('https://phanpy.social/#/'), uri
      expect(location).to match(/\A[\x21-\x7e]+\z/), uri
      expect(location.count('#')).to eq(1), uri
    end
  end

  describe 'the templates in WebFinger' do
    let(:owner) { create(:actor, username: 'owner', local: true) }

    def templates
      get '/.well-known/webfinger', params: { resource: "acct:#{owner.username}@#{domain}" }
      links = JSON.parse(response.body)['links'] # rubocop:disable Rails/ResponseParsedBody
      links.select { |link| link['template'] }.to_h { |link| [link['rel'], link['template']] }
    end

    it 'lead to the client when filled in the way Mastodon fills them' do
      status_uri = 'https://remote.example/users/alice/statuses/123'
      filled = templates.slice('http://ostatus.org/schema/1.0/subscribe', 'https://w3id.org/fep/3b86/Object')
                        .transform_values { |template| template.sub(/\{(uri|object)\}/, ERB::Util.url_encode(status_uri)) }

      expect(filled.keys).to contain_exactly('http://ostatus.org/schema/1.0/subscribe', 'https://w3id.org/fep/3b86/Object')
      filled.each_value do |url|
        expect(url).to start_with("#{base_url}/authorize_interaction?uri=")
        get url.delete_prefix(base_url)

        expect(response.headers['Location']).to eq("https://phanpy.social/#/#{status_uri}")
      end
    end

    it 'do not offer a compose page, which this server and the client do not have' do
      expect(templates.keys).to include('https://w3id.org/fep/3b86/Object')
      expect(templates.keys).not_to include('https://w3id.org/fep/3b86/Create')
    end
  end

  describe 'the client URL on the settings page' do
    let(:owner) { create(:actor, local: true, password: 'correct-horse-battery') }

    before { post '/login', params: { username: owner.username, password: 'correct-horse-battery' } }

    it 'shows Phanpy by default and saves another client URL' do
      get '/config'
      expect(response.body).to include('value="https://phanpy.social"')

      patch '/config', params: { config: { interaction_client_url: 'https://phanpy.example' } }
      expect(response).to redirect_to('/config')

      get '/config'
      expect(response.body).to include('value="https://phanpy.example"')
    end

    it 'goes back to Phanpy when the field is emptied' do
      InstanceConfig.set('interaction_client_url', 'https://phanpy.example')

      patch '/config', params: { config: { interaction_client_url: '' } }
      open_in_client('https://remote.example/@alice')

      expect(response.headers['Location']).to eq('https://phanpy.social/#/https://remote.example/@alice')
    end

    it 'saves the URL copied from the address bar of an open Phanpy' do
      patch '/config', params: { config: { interaction_client_url: ' https://phanpy.example/#/ ' } }
      expect(response).to redirect_to('/config')

      get '/config'
      expect(response.body).to include('value="https://phanpy.example"')
    end

    it 'says which field is wrong when the client URL cannot be saved' do
      patch '/config', params: { config: { instance_name: 'Changed', interaction_client_url: 'phanpy.example' } }

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include(I18n.t('config.invalid_interaction_client_url'))
      expect(InstanceConfig.get('instance_name')).not_to eq('Changed')
    end

    it 'refuses a value that would send the visitor somewhere other than the client' do
      InstanceConfig.set('interaction_client_url', 'https://phanpy.example')

      ['javascript:alert(1)', 'phanpy.example', 'https://phanpy.example/?next=', 'https://phanpy.example/#/x/',
       'https://user@phanpy.example'].each do |value|
        patch '/config', params: { config: { interaction_client_url: value } }

        expect(response).to have_http_status(:unprocessable_content), value
        expect(InstanceConfig.get('interaction_client_url')).to eq('https://phanpy.example'), value
      end
    end
  end
end
