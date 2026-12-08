# frozen_string_literal: true

require 'rails_helper'

# プロフィールの補足情報のリンクの持ち主の確認(rel="me")。リンク先のページがプロフィールのURLを
# rel="me" で指していれば、その欄の verified_at に時刻が入る(MastodonのVerifyLinkServiceと同じ)
RSpec.describe 'Profile link verification', type: :request do
  include ActiveJob::TestHelper
  include ActiveSupport::Testing::TimeHelpers

  let(:user) { create(:actor, password: 'correct-horse-battery') }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Test App', redirect_uri: 'https://localhost', confidential: false)
  end
  let(:access_token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application,
                                    scopes: 'read write follow', expires_in: 1.week)
  end
  let(:auth) { { 'Authorization' => "Bearer #{access_token.token}" } }
  # 動かすのは、リンクを確かめるジョブだけ
  let(:verify_job) { ->(job) { %w[VerifyProfileLinksJob].include?(job.class.name) } }
  # 取りに行くページ(URL => 本文)。無いURLは404。ほかの取得(HEADなど)も404
  let(:pages) { {} }

  before do
    allow(Resolv).to receive(:getaddresses).and_return(['93.184.216.34'])
    allow(OutboundHttp).to receive(:request).and_return(OutboundHttp::Response.new(code: 404, body: ''))
    allow(OutboundHttp).to receive(:get) do |url, **|
      pages.key?(url) ? OutboundHttp::Response.new(code: 200, body: pages[url]) : OutboundHttp::Response.new(code: 404, body: '')
    end
  end

  def page_linking_to(href, rel: 'me', tag: 'a')
    %(<html><head></head><body><#{tag} rel="#{rel}" href="#{href}">me</#{tag}></body></html>)
  end

  def save_fields(fields)
    perform_enqueued_jobs(only: verify_job) do
      patch '/api/v1/accounts/update_credentials', headers: auth,
                                                   params: { fields_attributes: fields.each_with_index.to_h { |field, index| [index.to_s, field] } }
    end
    expect(response).to have_http_status(:ok)
  end

  def own_fields
    get '/api/v1/accounts/verify_credentials', headers: auth
    response.parsed_body['fields']
  end

  describe "the owner's fields" do
    it 'marks only the link whose page points back to the profile page (/@username) with rel="me"' do
      pages['https://blog.example/'] = page_linking_to("#{Rails.application.config.activitypub.base_url}/@#{user.username}")
      pages['https://shop.example/'] = page_linking_to('https://elsewhere.example/@someone')

      save_fields([{ name: 'Blog', value: 'https://blog.example/' }, { name: 'Shop', value: 'https://shop.example/' },
                   { name: 'Note', value: 'I like tea' }])

      blog, shop, note = own_fields
      expect(Time.iso8601(blog['verified_at'])).to be_within(1.minute).of(Time.current)
      expect(shop['verified_at']).to be_nil
      expect(note['verified_at']).to be_nil
    end

    it 'does not fetch a link that is not https' do
      pages['http://plain.example/'] = page_linking_to(user.public_url)

      save_fields([{ name: 'Plain', value: 'http://plain.example/' }])

      expect(own_fields.first['verified_at']).to be_nil
      expect(OutboundHttp).not_to have_received(:get)
    end

    it 'keeps the mark while the value stays the same, without fetching again, and drops it when the value changes' do
      pages['https://blog.example/'] = page_linking_to(user.public_url)
      save_fields([{ name: 'Blog', value: 'https://blog.example/' }])
      verified_at = own_fields.first['verified_at']

      save_fields([{ name: 'My blog', value: 'https://blog.example/' }])

      expect(own_fields.first['verified_at']).to eq(verified_at)
      expect(OutboundHttp).to have_received(:get).once

      save_fields([{ name: 'My blog', value: 'https://blog.example/new' }])

      expect(own_fields.first['verified_at']).to be_nil
    end

    it 'checks again when the profile is saved after the page starts to link back' do
      save_fields([{ name: 'Blog', value: 'https://blog.example/' }])
      expect(own_fields.first['verified_at']).to be_nil

      pages['https://blog.example/'] = page_linking_to(user.public_url)
      save_fields([{ name: 'Blog', value: 'https://blog.example/' }])

      expect(own_fields.first['verified_at']).to be_present
    end

    it 'checks the links when the profile is saved on the config page' do
      pages['https://blog.example/'] = page_linking_to(user.public_url)
      post '/login', params: { username: user.username, password: 'correct-horse-battery' }

      perform_enqueued_jobs(only: verify_job) do
        patch '/config', params: { config: { instance_name: 'letter' },
                                   actor: { display_name: user.display_name, fields: [{ name: 'Blog', value: 'https://blog.example/' }] } }
      end

      expect(response).to redirect_to('/config')
      expect(own_fields.first['verified_at']).to be_present
    end

    it 'accepts a rel="me" link that redirects to the profile' do
      pages['https://blog.example/'] = page_linking_to('https://short.example/me')
      allow(OutboundHttp).to receive(:request)
        .with(:head, 'https://short.example/me')
        .and_return(OutboundHttp::Response.new(code: 301, headers: { 'Location' => user.public_url }))

      save_fields([{ name: 'Blog', value: 'https://blog.example/' }])

      expect(own_fields.first['verified_at']).to be_present
    end
  end

  describe 'fields of an account on another server' do
    let(:uri) { 'https://bots.example/users/kit' }
    let(:account) do
      create(:actor, :remote, ap_id: uri, username: 'kit', domain: 'bots.example', inbox_url: "#{uri}/inbox")
    end
    let(:link_value) do
      '<a href="https://kit.example/" rel="nofollow noopener me" target="_blank"><span class="invisible">https://</span>' \
        '<span class="">kit.example/</span><span class="invisible"></span></a>'
    end
    let(:document) do
      { 'id' => uri, 'type' => 'Person', 'preferredUsername' => 'kit', 'url' => 'https://bots.example/@kit',
        'inbox' => "#{uri}/inbox", 'outbox' => "#{uri}/outbox",
        'publicKey' => { 'id' => "#{uri}#main-key", 'owner' => uri, 'publicKeyPem' => account.public_key },
        'attachment' => [{ 'type' => 'PropertyValue', 'name' => 'Home', 'value' => link_value }] }
    end

    before do
      allow(HttpSignatureVerifier).to receive(:new).and_return(instance_double(HttpSignatureVerifier, verify!: true))
    end

    def deliver(object)
      activity = { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => "#{uri}#updates/#{SecureRandom.hex(4)}",
                   'type' => 'Update', 'actor' => uri, 'object' => object }
      headers = { 'Content-Type' => 'application/activity+json',
                  'Signature' => %(keyId="#{uri}#main-key",algorithm="rsa-sha256",headers="(request-target) host date",signature="x") }
      perform_enqueued_jobs(only: verify_job) { post '/inbox', params: activity.to_json, headers: headers }
      expect(response).to have_http_status(:accepted)
    end

    def account_fields
      get "/api/v1/accounts/#{account.id}", headers: auth
      response.parsed_body['fields']
    end

    it 'marks a link whose page points back to the profile page of the account' do
      pages['https://kit.example/'] = page_linking_to('HTTPS://BOTS.EXAMPLE/@kit', rel: 'Me authn', tag: 'link')

      deliver(document)

      expect(account_fields.first['verified_at']).to be_present
    end

    it 'compares with the id of the account when the document has no url' do
      pages['https://kit.example/'] = page_linking_to(uri)

      deliver(document.except('url'))

      expect(account_fields.first['verified_at']).to be_present
    end

    it 'drops the mark when the value of the field changes' do
      pages['https://kit.example/'] = page_linking_to('https://bots.example/@kit')
      deliver(document)

      deliver(document.merge('attachment' => [{ 'type' => 'PropertyValue', 'name' => 'Home',
                                                'value' => '<a href="https://kit.example/new">https://kit.example/new</a>' }]))

      expect(account_fields.first['verified_at']).to be_nil
    end

    it 'drops the mark when the profile page of the account moves, and checks against the new one' do
      pages['https://kit.example/'] = page_linking_to('https://bots.example/@kit')
      deliver(document)
      expect(account_fields.first['verified_at']).to be_present

      deliver(document.merge('url' => 'https://bots.example/@kitten'))

      expect(account_fields.first['verified_at']).to be_nil
    end

    it 'checks a mark again after a day and drops it when the page no longer points back', :memory_cache do
      pages['https://kit.example/'] = page_linking_to('https://bots.example/@kit')
      deliver(document)
      pages['https://kit.example/'] = '<html><body>moved</body></html>'

      deliver(document.merge('name' => 'Kit'))
      expect(account_fields.first['verified_at']).to be_present

      travel_to 25.hours.from_now do
        deliver(document.merge('name' => 'Kit the bot'))
        expect(account_fields.first['verified_at']).to be_nil
      end
      expect(OutboundHttp).to have_received(:get).with('https://kit.example/', anything).twice
    end

    it 'does not take the mark from the document' do
      verified = document['attachment'].map { |field| field.merge('verified_at' => '2026-01-01T00:00:00Z') }

      deliver(document.merge('attachment' => verified))

      expect(account_fields.first['verified_at']).to be_nil
    end

    it 'does not fetch a link whose text is not its address' do
      deliver(document.merge('attachment' => [{ 'type' => 'PropertyValue', 'name' => 'Home',
                                                'value' => '<a href="https://kit.example/">my site</a>' }]))

      expect(account_fields.first['verified_at']).to be_nil
      expect(OutboundHttp).not_to have_received(:get)
    end

    it 'does not fetch the same unverified link again on every update', :memory_cache do
      deliver(document)
      deliver(document.merge('name' => 'Kit'))

      expect(account_fields.first['verified_at']).to be_nil
      expect(OutboundHttp).to have_received(:get).with('https://kit.example/', anything).once
    end
  end
end
