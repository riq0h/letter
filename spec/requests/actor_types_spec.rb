# frozen_string_literal: true

require 'rails_helper'

# アカウントとして扱うアクターは、Person・Serviceに限らずMastodonと同じ5種類(Application・Group・Organization・Person・Service)
RSpec.describe 'Accounts of every actor type', type: :request do
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Test App', redirect_uri: 'https://localhost', confidential: false)
  end
  let(:access_token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: owner.id, application: application,
                                    scopes: 'read', expires_in: 2.hours)
  end
  let(:auth) { { 'Authorization' => "Bearer #{access_token.token}" } }

  def actor_document(type, uri)
    { 'id' => uri, 'type' => type, 'preferredUsername' => 'club', 'name' => 'Club', 'inbox' => "#{uri}/inbox",
      'outbox' => "#{uri}/outbox", 'publicKey' => { 'id' => "#{uri}#main-key", 'owner' => uri, 'publicKeyPem' => 'x' } }
  end

  it 'finds a group by @name@domain and registers it as a group' do
    uri = 'https://groups.example/users/club'
    allow_any_instance_of(WebFingerService).to receive(:fetch_actor_data).and_return(actor_document('Group', uri))

    Search::RemoteResolverService.new.resolve_remote_account('club@groups.example')

    expect(Actor.find_by(ap_id: uri)).to have_attributes(actor_type: 'Group', username: 'club', domain: 'groups.example')
  end

  it 'registers an Application actor as an account when fetching it' do
    uri = 'https://apps.example/users/helper'
    allow(ActivityPubHttpClient).to receive(:fetch_verified).with(uri).and_return(actor_document('Application', uri))
    fetcher = ActorFetcher.new

    fetcher.create_actor_from_data(uri, fetcher.fetch_actor_data(uri))

    expect(Actor.find_by(ap_id: uri)).to have_attributes(actor_type: 'Application', domain: 'apps.example')
  end

  it 'reads a type given as a list, and keeps the account type it knows' do
    expect(ActorFetcher.actor_type?(%w[Person Something])).to be(true)
    expect(ActorFetcher.actor_type?('Note')).to be(false)
    expect(ActorFetcher.actor_type_of(%w[Something Service])).to eq('Service')
  end

  it 'turns an account into a bot when its profile Update says it is a Service now' do
    account = create(:actor, :remote, domain: 'bots.example', ap_id: 'https://bots.example/users/kit', actor_type: 'Person')
    allow(HttpSignatureVerifier).to receive(:new).and_return(instance_double(HttpSignatureVerifier, verify!: true))
    activity = { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => "#{account.ap_id}#updates/2", 'type' => 'Update',
                 'actor' => account.ap_id,
                 'object' => actor_document(%w[Service Something], account.ap_id).merge('preferredUsername' => 'kit') }
    signature = %(keyId="#{account.ap_id}#main-key",algorithm="rsa-sha256",headers="(request-target) host date",signature="x")

    post '/inbox', params: activity.to_json, headers: { 'Content-Type' => 'application/activity+json', 'Signature' => signature }

    expect(account.reload.actor_type).to eq('Service')
  end

  it 'applies a profile Update from a bot account' do
    bot = create(:actor, :remote, domain: 'bots.example', ap_id: 'https://bots.example/users/helper', actor_type: 'Service',
                                  display_name: 'Old name')
    allow(HttpSignatureVerifier).to receive(:new).and_return(instance_double(HttpSignatureVerifier, verify!: true))
    activity = { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => "#{bot.ap_id}#updates/1", 'type' => 'Update',
                 'actor' => bot.ap_id,
                 'object' => actor_document('Service', bot.ap_id).merge('name' => 'New name', 'preferredUsername' => 'helper') }
    signature = %(keyId="#{bot.ap_id}#main-key",algorithm="rsa-sha256",headers="(request-target) host date",signature="x")

    post '/inbox', params: activity.to_json, headers: { 'Content-Type' => 'application/activity+json', 'Signature' => signature }

    expect(response).to have_http_status(:accepted)
    expect(bot.reload.display_name).to eq('New name')
  end

  it 'tells clients that a Group account is a group' do
    group = create(:actor, :remote, domain: 'groups.example', ap_id: 'https://groups.example/users/club', actor_type: 'Group')

    get "/api/v1/accounts/#{group.id}", headers: auth

    expect(response.parsed_body['group']).to be(true)
  end
end
