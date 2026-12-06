# frozen_string_literal: true

require 'rails_helper'

# 投稿の言語。他サーバの投稿は文書(contentMapなど)に書かれた言語を使い、書かれていなければ空にする。
# 自分の投稿は既定の言語で補い、送る文書には contentMap を付ける(Mastodonと同じ)
RSpec.describe 'Post language', type: :request do
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:remote) { create(:actor, :remote, domain: 'remote.example', ap_id: 'https://remote.example/users/alice') }
  let(:note_id) { 'https://remote.example/notes/1' }

  def note(extra = {})
    { 'id' => note_id, 'type' => 'Note', 'attributedTo' => remote.ap_id, 'content' => '<p>Hello</p>',
      'to' => ['https://www.w3.org/ns/activitystreams#Public'], 'published' => Time.current.iso8601 }.merge(extra)
  end

  def stored
    ActivityPubObject.find_by(ap_id: note_id)
  end

  describe 'a post from another server' do
    let(:verifier) { instance_double(HttpSignatureVerifier, verify!: true) }

    before do
      allow(HttpSignatureVerifier).to receive(:new).and_return(verifier)
      create(:follow, :accepted, actor: owner, target_actor: remote)
    end

    def deliver(type, object)
      activity = { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => "#{remote.ap_id}/activities/#{SecureRandom.hex(4)}",
                   'type' => type, 'actor' => remote.ap_id, 'object' => object }
      signature = %(keyId="#{remote.ap_id}#main-key",algorithm="rsa-sha256",headers="(request-target) host date",signature="x")
      post '/inbox', params: activity.to_json,
                     headers: { 'Content-Type' => 'application/activity+json', 'Signature' => signature }
    end

    it 'takes the language from the contentMap' do
      deliver('Create', note('contentMap' => { 'en' => '<p>Hello</p>' }))

      expect(response).to have_http_status(:accepted)
      expect(stored.language).to eq('en')
    end

    it 'leaves the language empty when the post does not name one' do
      deliver('Create', note)

      expect(response).to have_http_status(:accepted)
      expect(stored.language).to be_nil
    end

    it 'takes the language of a fetched post the same way' do
      resolver = Search::RemoteResolverService.new

      german = resolver.send(:create_remote_object, note('contentMap' => { 'de' => '<p>Hallo</p>' }))
      unnamed = resolver.send(:create_remote_object, note('id' => 'https://remote.example/notes/2'))

      expect(german.language).to eq('de')
      expect(unnamed.language).to be_nil
    end

    it 'changes the language when the post is edited' do
      deliver('Create', note('contentMap' => { 'en' => '<p>Hello</p>' }))

      deliver('Update', note('content' => '<p>Hallo</p>', 'contentMap' => { 'de' => '<p>Hallo</p>' },
                             'updated' => Time.current.iso8601))
      expect(stored.language).to eq('de')

      deliver('Update', note('content' => '<p>Hallo!</p>', 'updated' => 1.minute.from_now.iso8601))
      expect(stored.language).to be_nil
    end
  end

  describe 'a post on this server' do
    let(:application) do
      Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback', confidential: false)
    end
    let(:token) do
      Doorkeeper::AccessToken.create!(resource_owner_id: owner.id, application: application, scopes: 'read write',
                                      expires_in: 2.hours)
    end
    let(:auth) { { 'Authorization' => "Bearer #{token.token}" } }

    def create_status(params = {})
      post '/api/v1/statuses', params: { status: 'Hello' }.merge(params), headers: auth
      ActivityPubObject.find(response.parsed_body['id'])
    end

    it 'uses the language chosen by the client' do
      expect(create_status(language: 'en').language).to eq('en')
    end

    it 'uses the default language of the user when the client chooses none' do
      owner.update_setting('posting:default:language', 'de')

      expect(create_status.language).to eq('de')
      expect(create_status(language: '').language).to eq('de')
    end

    it 'uses the default locale of the server when the user has no default language' do
      owner.update_setting('posting:default:language', '')
      allow(Rails.application.config.activitypub).to receive(:default_locale).and_return('fr')

      expect(create_status.language).to eq('fr')
    end

    it 'normalizes the chosen language, and uses the default for one that is not a language tag' do
      owner.update_setting('posting:default:language', 'de')

      expect(create_status(language: 'EN').language).to eq('en')
      expect(create_status(language: 'zh-tw').language).to eq('zh-TW')
      expect(create_status(language: '<b>en</b>').language).to eq('de')
      expect(create_status(language: 'Klingon please').language).to eq('de')
    end

    it 'keeps the language chosen for a scheduled post' do
      scheduled = create(:scheduled_status, actor: owner, params: { 'status' => 'Later', 'language' => 'en' })

      expect(PublishScheduledStatusOrganizer.call(scheduled).status.language).to eq('en')
    end

    it 'uses the default for a scheduled post whose language is not a language tag' do
      scheduled = create(:scheduled_status, actor: owner, params: { 'status' => 'Later', 'language' => 'not a language' })

      expect(PublishScheduledStatusOrganizer.call(scheduled).status.language).to eq('ja')
    end

    it 'keeps the language when an edit does not send one' do
      status = create_status(language: 'en')

      put "/api/v1/statuses/#{status.id}", params: { status: 'Edited', language: '' }, headers: auth

      expect(response).to have_http_status(:ok)
      expect(status.reload.language).to eq('en')
    end

    it 'keeps the language when an edit sends one that is not a language tag' do
      status = create_status(language: 'en')

      put "/api/v1/statuses/#{status.id}", params: { status: 'Edited', language: 'not a language' }, headers: auth
      expect(status.reload.language).to eq('en')

      put "/api/v1/statuses/#{status.id}", params: { status: 'Edited again', language: 'DE' }, headers: auth
      expect(status.reload.language).to eq('de')
    end
  end

  describe 'the document sent to other servers' do
    it 'names the language in contentMap, with the same content as content' do
      quoted = create(:activity_pub_object, :remote, actor: remote)
      status = create(:activity_pub_object, actor: owner, content: '<p>Look</p>', language: 'en')
      QuotePost.create!(actor: owner, object: status, quoted_object: quoted, ap_id: "#{status.ap_id}#quote")

      document = ActivityPubObjectSerializer.new(status).to_activitypub

      expect(document['content']).to include('quote-inline')
      expect(document['contentMap']).to eq('en' => document['content'])
    end

    it 'has no contentMap when the post has no language' do
      status = create(:activity_pub_object, actor: owner)
      status.update_column(:language, nil)

      expect(ActivityPubObjectSerializer.new(status).to_activitypub).not_to have_key('contentMap')
    end
  end

  it 'shows the language of the post in search results' do
    application = Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback', confidential: false)
    token = Doorkeeper::AccessToken.create!(resource_owner_id: owner.id, application: application, scopes: 'read', expires_in: 2.hours)
    create(:activity_pub_object, actor: owner, content: 'Searchable words', language: 'en')

    get '/api/v2/search', params: { q: 'Searchable', type: 'statuses' }, headers: { 'Authorization' => "Bearer #{token.token}" }

    expect(response.parsed_body['statuses'].pluck('language')).to eq(['en'])
  end
end
