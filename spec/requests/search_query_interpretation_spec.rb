# frozen_string_literal: true

require 'rails_helper'

# 検索語の読み方(/api/v2/search と /api/v1/accounts/search)
RSpec.describe 'Search query interpretation', type: :request do
  let(:user) { create(:actor, username: 'owner', display_name: 'Owner') }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Test App', redirect_uri: 'https://localhost', confidential: false)
  end
  let(:access_token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application,
                                    scopes: 'read', expires_in: 2.hours)
  end
  let(:auth) { { 'Authorization' => "Bearer #{access_token.token}" } }
  let(:base_url) { Rails.application.config.activitypub.base_url }

  def remote(username, domain, display_name: 'Someone', **attrs)
    create(:actor, :remote, username: username, domain: domain, display_name: display_name,
                            ap_id: "https://#{domain}/users/#{username}", **attrs)
  end

  def actor_document(id)
    { 'id' => id, 'type' => 'Person', 'preferredUsername' => 'alice', 'name' => 'Alice',
      'inbox' => "#{id}/inbox", 'outbox' => "#{id}/outbox",
      'publicKey' => { 'id' => "#{id}#main-key", 'owner' => id,
                       'publicKeyPem' => OpenSSL::PKey::RSA.generate(2048).public_key.to_pem } }
  end

  def search(**params)
    get '/api/v2/search', params: params, headers: auth
    response.parsed_body
  end

  before do
    allow(ActivityPubHttpClient).to receive(:fetch_verified).and_return(nil)
    allow_any_instance_of(WebFingerService).to receive(:fetch_actor_data).and_return(nil)
    allow(OutboundHttp).to receive(:get).and_raise('no outbound request expected')
  end

  describe 'a word with a dot' do
    it 'searches posts and contacts no other server' do
      post = create(:activity_pub_object, :note, actor: user, local: true, visibility: 'public',
                                                 content: '<p>node.js の話を書いた</p>')

      body = search(q: 'node.js', resolve: 'true')

      expect(body['statuses'].pluck('id')).to eq([post.id.to_s])
      expect(ActivityPubHttpClient).not_to have_received(:fetch_verified)
      expect(OutboundHttp).not_to have_received(:get)
    end

    it 'lists known accounts of a domain without discovering more' do
      remote('alice', 'remote.example')

      body = search(q: 'remote.example', resolve: 'true')

      expect(body['accounts'].pluck('acct')).to eq(['alice@remote.example'])
      expect(OutboundHttp).not_to have_received(:get)
    end
  end

  describe 'accounts' do
    it 'returns followed remote accounts for a partial name in v2 and v1 alike' do
      followed = remote('alice', 'remote.example')
      create(:follow, actor: user, target_actor: followed, accepted: true)
      remote('alicia', 'other.example')

      expect(search(q: 'ali', type: 'accounts')['accounts'].pluck('acct')).to eq(['alice@remote.example', 'alicia@other.example'])

      get '/api/v1/accounts/search', params: { q: '@ali' }, headers: auth
      expect(response.parsed_body.pluck('acct')).to eq(['alice@remote.example', 'alicia@other.example'])
    end

    it 'finds a known user@domain through accounts/search without resolve' do
      remote('alice', 'remote.example')

      get '/api/v1/accounts/search', params: { q: 'alice@remote.example' }, headers: auth

      expect(response.parsed_body.pluck('acct')).to eq(['alice@remote.example'])
    end

    it 'treats a negative limit as its absolute value' do
      %w[ali alice alicia].each { |name| remote(name, 'remote.example') }

      get '/api/v1/accounts/search', params: { q: 'ali', limit: -2 }, headers: auth

      expect(response.parsed_body.size).to eq(2)
    end

    it 'does not search posts for a handle or for a word that starts with #' do
      create(:activity_pub_object, :note, actor: user, local: true, visibility: 'public',
                                          content: '<p>alice@remote.example に #ramen の店を連絡する</p>')

      expect(search(q: 'alice@remote.example')['statuses']).to be_empty
      expect(search(q: '#ramen')['statuses']).to be_empty
    end

    it 'finds no account for text that contains @ and a space' do
      remote('alice', 'remote.example')

      expect(search(q: 'hello alice@remote.example')['accounts']).to be_empty
    end
  end

  describe 'hashtags' do
    it 'matches the beginning of the name' do
      Tag.create!(name: 'ramen', usage_count: 3)
      Tag.create!(name: 'ramenwalker', usage_count: 9)
      Tag.create!(name: 'tokyoramen', usage_count: 20)

      expect(search(q: '#Ramen', type: 'hashtags')['hashtags'].pluck('name')).to eq(%w[ramenwalker ramen])
    end
  end

  describe 'a URL' do
    it 'resolves a profile URL to the account when resolve is set' do
      id = 'https://remote.example/users/alice'
      allow(ActivityPubHttpClient).to receive(:fetch_verified)
        .with('https://remote.example/@alice', signing_actor: user, follow_alternate: true).and_return(actor_document(id))

      body = search(q: 'https://remote.example/@alice', resolve: 'true')

      expect(body['accounts'].pluck('acct')).to eq(['alice@remote.example'])
      expect(body['statuses']).to be_empty
      expect(Actor.find_by(ap_id: id)).to be_present
    end

    it 'returns a known account for its id URL without fetching' do
      remote('alice', 'remote.example')

      body = search(q: 'https://remote.example/users/alice', resolve: 'true')

      expect(body['accounts'].pluck('acct')).to eq(['alice@remote.example'])
      expect(ActivityPubHttpClient).not_to have_received(:fetch_verified)
    end

    it 'returns a status for a status URL' do
      author = remote('alice', 'remote.example')
      note = create(:activity_pub_object, :note, actor: author, local: false, visibility: 'public',
                                                 ap_id: 'https://remote.example/notes/1')
      allow(ActivityPubHttpClient).to receive(:fetch_verified)
        .with('https://remote.example/@alice/1', signing_actor: user, follow_alternate: true)
        .and_return('id' => note.ap_id, 'type' => 'Note', 'attributedTo' => author.ap_id)

      body = search(q: 'https://remote.example/@alice/1', resolve: 'true')

      expect(body['statuses'].pluck('id')).to eq([note.id.to_s])
      expect(body['accounts']).to be_empty
    end

    # 他サーバへの要求は、このサーバのアカウントで署名して送る(MastodonのFetchResourceServiceと同じ)
    context 'when the URL is fetched from the other server' do
      let(:author) { remote('alice', 'remote.example') }
      let(:requests) { [] }

      def web_page(head = '')
        OutboundHttp::Response.new(code: 200, headers: { 'Content-Type' => 'text/html; charset=utf-8' },
                                   body: "<!DOCTYPE html><html><head>#{head}</head><body>hello</body></html>")
      end

      def note_document(id)
        OutboundHttp::Response.new(
          code: 200, headers: { 'Content-Type' => 'application/activity+json' },
          body: { 'id' => id, 'type' => 'Note', 'attributedTo' => author.ap_id, 'content' => '<p>hello from the blog</p>',
                  'published' => 1.hour.ago.iso8601, 'to' => ['https://www.w3.org/ns/activitystreams#Public'] }.to_json
        )
      end

      # ブロックは要求のURLと署名の有無から応答を返す(nil なら 404)
      def serve
        allow(ActivityPubHttpClient).to receive(:fetch_verified).and_call_original
        allow_any_instance_of(ActivityPubHttpClient).to receive(:validate_url_for_ssrf!).and_return(true)
        allow(OutboundHttp).to receive(:get) do |url, headers:, **|
          signed = headers['Signature'].to_s.include?(%(keyId="#{user.ap_id}#main-key"))
          requests << [url, signed ? :signed : :unsigned]
          yield(url, signed) || OutboundHttp::Response.new(code: 404)
        end
      end

      it 'asks for an ordinary web page only once, with a signature, and finds nothing' do
        url = 'https://news.example/articles/1'
        serve { |requested| web_page('<title>news</title>') if requested == url }

        body = search(q: url, resolve: 'true', type: 'statuses', limit: 1)

        expect(body['statuses']).to be_empty
        expect(requests).to eq([[url, :signed]])
      end

      it 'resolves in one request a status that its server shows as a web page to unsigned requests' do
        note_id = 'https://remote.example/notes/7'
        serve { |requested, signed| (signed ? note_document(note_id) : web_page) if requested == note_id }

        body = search(q: note_id, resolve: 'true')

        expect(body['statuses'].pluck('uri')).to eq([note_id])
        expect(requests).to eq([[note_id, :signed]])
      end

      # 内容交渉をせず、ページの <link rel="alternate"> だけでActivityPubの文書を示すサイト
      it 'returns the status that a web page points to as its ActivityPub document' do
        page_url = 'https://remote.example/blog/hello'
        note_id = 'https://remote.example/ap/notes/7'
        serve do |requested|
          { page_url => web_page(%(<link rel="alternate" type="application/activity+json" href="#{note_id}">)),
            note_id => note_document(note_id) }[requested]
        end

        body = search(q: page_url, resolve: 'true')

        expect(body['statuses'].pluck('uri')).to eq([note_id])
        expect(body['statuses'].first['content']).to include('hello from the blog')
        expect(body['accounts']).to be_empty
        expect(requests).to eq([[page_url, :signed], [note_id, :signed]])
      end

      # 文書のidがプロフィールのURLと違うので、名乗ったidを取り直して確かめる
      it 'resolves a profile URL that its server shows as a web page to unsigned requests' do
        profile_url = 'https://remote.example/@alice'
        id = 'https://remote.example/users/alice'
        actor = OutboundHttp::Response.new(code: 200, headers: { 'Content-Type' => 'application/activity+json' },
                                           body: actor_document(id).to_json)
        serve { |requested, signed| (signed ? actor : web_page) if [profile_url, id].include?(requested) }

        body = search(q: profile_url, resolve: 'true')

        expect(body['accounts'].pluck('acct')).to eq(['alice@remote.example'])
        expect(requests).to eq([[profile_url, :signed], [id, :signed]])
      end
    end

    it 'returns nothing when the type does not match the resolved object' do
      remote('alice', 'remote.example')

      expect(search(q: 'https://remote.example/users/alice', resolve: 'true', type: 'statuses')['accounts']).to be_empty
    end

    it 'does not fetch without resolve' do
      body = search(q: 'https://remote.example/@alice')

      expect(body['accounts']).to be_empty
      expect(ActivityPubHttpClient).not_to have_received(:fetch_verified)
    end

    it 'finds the local account by its profile URL' do
      expect(search(q: "#{base_url}/@owner")['accounts'].pluck('username')).to eq(['owner'])
      expect(search(q: "#{base_url}/users/owner")['accounts'].pluck('username')).to eq(['owner'])
    end

    context 'when the scheme is written in capital letters' do
      it 'resolves the URL when resolve is set' do
        id = 'https://remote.example/users/alice'
        allow(ActivityPubHttpClient).to receive(:fetch_verified)
          .with('https://remote.example/@alice', signing_actor: user, follow_alternate: true).and_return(actor_document(id))

        body = search(q: 'HTTPS://remote.example/@alice', resolve: 'true')

        expect(body['accounts'].pluck('acct')).to eq(['alice@remote.example'])
        expect(body['statuses']).to be_empty
      end

      it 'returns a known account for its id URL without fetching' do
        remote('alice', 'remote.example')

        body = search(q: 'Https://remote.example/users/alice', resolve: 'true')

        expect(body['accounts'].pluck('acct')).to eq(['alice@remote.example'])
        expect(ActivityPubHttpClient).not_to have_received(:fetch_verified)
      end

      it 'finds the local account by its profile URL' do
        url = "#{base_url}/@owner".sub('http', 'HTTP')

        expect(search(q: url)['accounts'].pluck('username')).to eq(['owner'])
      end
    end
  end
end
