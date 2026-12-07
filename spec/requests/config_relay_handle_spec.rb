# frozen_string_literal: true

require 'rails_helper'

# 設定画面で、リレーをハンドル(@relay@relay.example)で登録する。
# 相手のサーバの応答(WebFingerとアクターの文書)は OutboundHttp.get を差し替えて返す
RSpec.describe 'Adding a relay by its handle on the config page', type: :request do
  let(:user) { create(:actor, password: 'correct-horse-battery') }
  let(:sender) { instance_double(ActivitySender) }
  let(:sent) { [] }
  let(:documents) { {} }
  let(:actor_uri) { 'https://relay.example/users/relay' }
  let(:inbox_url) { 'https://relay.example/users/relay/inbox' }

  before do
    allow(ActivitySender).to receive(:new).and_return(sender)
    allow(sender).to receive(:send_activity) { |**args| sent << args and { success: true, code: 202 } }
    allow(Resolv).to receive(:getaddresses).and_return(['93.184.216.34'])
    allow(OutboundHttp).to receive(:get) do |url, **|
      documents[url.to_s] || OutboundHttp::Response.new(code: 404, body: '')
    end
    post '/login', params: { username: user.username, password: 'correct-horse-battery' }
  end

  def serve_webfinger(acct, actor)
    domain = acct.split('@').last
    url = "https://#{domain}/.well-known/webfinger?#{URI.encode_www_form(resource: "acct:#{acct}")}"
    body = { subject: "acct:#{acct}",
             links: [{ rel: 'self', type: 'application/activity+json', href: actor }] }.to_json
    documents[url] = OutboundHttp::Response.new(code: 200, body: body, headers: { 'content-type' => 'application/jrd+json' })
  end

  def serve_actor(uri, type: 'Application', username: 'relay', inbox: "#{uri}/inbox")
    body = { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => uri, 'type' => type,
             'preferredUsername' => username, 'inbox' => inbox,
             'endpoints' => { 'sharedInbox' => "https://#{URI.parse(uri).host}/inbox" } }.to_json
    documents[uri] = OutboundHttp::Response.new(code: 200, body: body,
                                                headers: { 'content-type' => 'application/activity+json' })
  end

  def redirect_to_url(location)
    OutboundHttp::Response.new(code: 302, body: '', headers: { 'location' => location })
  end

  def add_relay(entry)
    post '/config/relays', params: { inbox_url: entry }
  end

  it 'registers the relay with the inbox of its actor and subscribes through that inbox' do
    serve_webfinger('relay@relay.example', actor_uri)
    serve_actor(actor_uri)

    add_relay('@relay@relay.example')

    expect(flash[:notice]).to eq(I18n.t('relays.added'))
    relay = Relay.sole
    expect(relay.inbox_url).to eq(inbox_url)
    expect(relay.actor_uri).to eq(actor_uri)
    expect(sent).to be_empty

    patch "/config/relays/#{relay.id}", params: { action_type: 'enable' }

    expect(sent.sole).to include(target_inbox: inbox_url)
    expect(sent.sole[:activity]).to include('type' => 'Follow', 'object' => 'https://www.w3.org/ns/activitystreams#Public')
    expect(relay.reload).to be_pending
  end

  it 'accepts a handle written without the leading @' do
    serve_webfinger('relay@relay.example', actor_uri)
    serve_actor(actor_uri, type: 'Service')

    add_relay('relay@relay.example')

    expect(Relay.sole.inbox_url).to eq(inbox_url)
  end

  it 'accepts a relay whose actor lives on another host that answers for it' do
    actor_on_other_host = 'https://social.relay.example/actor'
    serve_webfinger('relay@relay.example', actor_on_other_host)
    serve_webfinger('relay@social.relay.example', actor_on_other_host)
    serve_actor(actor_on_other_host, inbox: 'https://social.relay.example/inbox')

    add_relay('@relay@relay.example')

    expect(Relay.sole).to have_attributes(inbox_url: 'https://social.relay.example/inbox', actor_uri: actor_on_other_host)
  end

  it 'still registers an inbox URL as entered' do
    add_relay('https://relay.example/custom/inbox')

    expect(Relay.sole.inbox_url).to eq('https://relay.example/custom/inbox')
    expect(OutboundHttp).not_to have_received(:get)
  end

  describe 'a handle that cannot be used' do
    it 'registers nothing and says so when the handle is not found' do
      add_relay('@nobody@relay.example')

      expect(response).to redirect_to('/config/relays')
      expect(flash[:alert]).to eq(I18n.t('relays.handle.not_found', handle: '@nobody@relay.example'))
      expect(Relay.count).to eq(0)
    end

    it 'registers nothing and says so when the WebFinger answer is malformed' do
      serve_webfinger('relay@relay.example', actor_uri)
      serve_actor(actor_uri)
      malformed = { subject: 'acct:relay@relay.example', links: { rel: 'self', href: actor_uri } }.to_json
      documents[documents.keys.first] = OutboundHttp::Response.new(code: 200, body: malformed)

      add_relay('@relay@relay.example')

      expect(response).to redirect_to('/config/relays')
      expect(flash[:alert]).to eq(I18n.t('relays.handle.not_found', handle: '@relay@relay.example'))
      expect(Relay.count).to eq(0)
    end

    it 'registers nothing and says so when the actor document cannot be fetched' do
      serve_webfinger('relay@relay.example', actor_uri)
      documents[actor_uri] = OutboundHttp::Response.new(code: 503, body: '')

      add_relay('@relay@relay.example')

      expect(flash[:alert]).to eq(I18n.t('relays.handle.not_found', handle: '@relay@relay.example'))
      expect(Relay.count).to eq(0)
    end

    it 'registers nothing and says so when the account is a person, not a relay' do
      serve_webfinger('ren@social.example', 'https://social.example/users/ren')
      serve_actor('https://social.example/users/ren', type: 'Person', username: 'ren')

      add_relay('@ren@social.example')

      expect(flash[:alert]).to eq(I18n.t('relays.handle.not_a_relay', handle: '@ren@social.example', type: 'Person'))
      expect(Relay.count).to eq(0)
    end

    it 'registers nothing when the handle points to an actor that its own server does not confirm' do
      serve_webfinger('relay@relay.example', 'https://other.example/actor')
      serve_actor('https://other.example/actor')

      add_relay('@relay@relay.example')

      message = I18n.t('relays.handle.unconfirmed', handle: '@relay@relay.example', actor: 'https://other.example/actor')
      expect(flash[:alert]).to eq(message)
      expect(Relay.count).to eq(0)
    end

    it 'does not take an actor that also calls itself a person for a relay' do
      serve_webfinger('ren@social.example', 'https://social.example/users/ren')
      serve_actor('https://social.example/users/ren', type: %w[Person Service], username: 'ren')

      add_relay('@ren@social.example')

      expect(flash[:alert]).to eq(I18n.t('relays.handle.not_a_relay', handle: '@ren@social.example', type: 'Person'))
      expect(Relay.count).to eq(0)
    end

    it 'registers nothing when the actor document claims an id on another host' do
      serve_webfinger('relay@relay.example', actor_uri)
      documents[actor_uri] = serve_actor('https://victim.example/actor')
      documents.delete('https://victim.example/actor')

      add_relay('@relay@relay.example')

      expect(flash[:alert]).to eq(I18n.t('relays.handle.not_found', handle: '@relay@relay.example'))
      expect(Relay.count).to eq(0)
    end

    it 'registers nothing when the actor URL redirects to another host' do
      serve_webfinger('relay@relay.example', actor_uri)
      documents['https://other.example/actor'] = serve_actor(actor_uri)
      documents[actor_uri] = redirect_to_url('https://other.example/actor')

      add_relay('@relay@relay.example')

      expect(flash[:alert]).to eq(I18n.t('relays.handle.not_found', handle: '@relay@relay.example'))
      expect(Relay.count).to eq(0)
    end

    it 'registers nothing when the other host answers for a different actor' do
      serve_webfinger('relay@relay.example', 'https://other.example/actor')
      serve_actor('https://other.example/actor')
      serve_webfinger('relay@other.example', 'https://other.example/someone-else')
      serve_actor('https://other.example/someone-else')

      add_relay('@relay@relay.example')

      message = I18n.t('relays.handle.unconfirmed', handle: '@relay@relay.example', actor: 'https://other.example/actor')
      expect(flash[:alert]).to eq(message)
      expect(Relay.count).to eq(0)
    end

    it 'does not follow a WebFinger redirect to an internal address' do
      serve_webfinger('relay@relay.example', actor_uri)
      documents[documents.keys.sole] = redirect_to_url('http://127.0.0.1/.well-known/webfinger')

      add_relay('@relay@relay.example')

      expect(flash[:alert]).to eq(I18n.t('relays.handle.not_found', handle: '@relay@relay.example'))
      expect(Relay.count).to eq(0)
      expect(OutboundHttp).to have_received(:get).once
    end

    it 'registers nothing and says so when the inbox of the actor is an internal address' do
      serve_webfinger('relay@relay.example', actor_uri)
      serve_actor(actor_uri, inbox: 'https://10.0.0.5/inbox')

      add_relay('@relay@relay.example')

      expect(flash[:alert]).to eq(I18n.t('relays.handle.no_inbox', handle: '@relay@relay.example'))
      expect(Relay.count).to eq(0)
    end

    it 'still shows the reason when the server sends a very long actor type' do
      serve_webfinger('relay@relay.example', actor_uri)
      serve_actor(actor_uri, type: 'X' * 6000)

      add_relay('@relay@relay.example')

      expect(response).to redirect_to('/config/relays')
      expect(flash[:alert]).to start_with('@relay@relay.example')
      expect(flash[:alert].length).to be < 500
      expect(Relay.count).to eq(0)
    end

    it 'still shows the reason when the handle points to a very long actor URL on another host' do
      long_actor = "https://other.example/#{'a' * 6000}"
      serve_webfinger('relay@relay.example', long_actor)
      serve_actor(long_actor)

      add_relay('@relay@relay.example')

      expect(response).to redirect_to('/config/relays')
      expect(flash[:alert]).to include('https://other.example/aaa')
      expect(flash[:alert].length).to be < 500
      expect(Relay.count).to eq(0)
    end

    it 'registers nothing for an account on this server' do
      handle = "@#{user.username}@#{Rails.application.config.activitypub.domain}"

      add_relay(handle)

      expect(flash[:alert]).to eq(I18n.t('relays.handle.local', handle: handle))
      expect(Relay.count).to eq(0)
      expect(OutboundHttp).not_to have_received(:get)
    end
  end

  describe 'a relay that is already registered' do
    before do
      serve_webfinger('relay@relay.example', actor_uri)
      serve_actor(actor_uri)
    end

    it 'is not registered again by its handle when it was registered by the same inbox URL' do
      existing = create(:relay, :accepted, inbox_url: inbox_url)

      add_relay('@relay@relay.example')

      expect(flash[:alert]).to eq(I18n.t('relays.already_registered'))
      expect(Relay.all).to contain_exactly(existing)
      expect(existing.reload).to be_accepted
    end

    it 'is not registered again by its handle when it is known by its actor under another inbox' do
      existing = create(:relay, :accepted, inbox_url: 'https://relay.example/inbox')
      existing.update!(actor_uri: actor_uri)

      add_relay('@relay@relay.example')

      expect(flash[:alert]).to eq(I18n.t('relays.already_registered'))
      expect(Relay.all).to contain_exactly(existing)
    end

    it 'is not registered again by its inbox URL when it was registered by its handle' do
      add_relay('@relay@relay.example')
      add_relay("#{inbox_url}/")

      expect(flash[:alert]).to eq(I18n.t('relays.already_registered'))
      expect(Relay.count).to eq(1)
    end
  end
end
