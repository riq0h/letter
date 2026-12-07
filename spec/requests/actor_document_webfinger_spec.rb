# frozen_string_literal: true

require 'rails_helper'

# FEP-2c59: アカウントの文書に、そのアカウントのハンドルを webfinger として載せる。
# 載せたハンドルをWebFingerで引くと、文書の id と同じURLが返る(受け取る側はこれを確かめてから使う)
RSpec.describe 'webfinger in the actor document', type: :request do
  let(:actor) { create(:actor, local: true, username: 'hana') }
  let(:domain) { Rails.application.config.activitypub.domain }

  # activity+json・jrd+json の応答は parsed_body では読まれないので、明示的に読む
  def body
    JSON.parse(response.body) # rubocop:disable Rails/ResponseParsedBody
  end

  def actor_document
    get "/users/#{actor.username}", headers: { 'Accept' => 'application/activity+json' }
    body
  end

  it 'names the account by user@domain, without the acct: scheme' do
    expect(actor_document).to include('webfinger' => "hana@#{domain}", 'preferredUsername' => 'hana')
  end

  it 'defines the term as the FEP-2c59 context does' do
    terms = actor_document['@context'].grep(Hash).reduce({}, :merge)

    expect(terms['webfinger']).to eq('@id' => 'https://purl.archive.org/socialweb/webfinger#webfinger',
                                     '@type' => 'http://www.w3.org/2001/XMLSchema#string')
  end

  it 'loops back: WebFinger for that handle links to the id of the document' do
    document = actor_document

    get '/.well-known/webfinger', params: { resource: "acct:#{document['webfinger']}" }

    answer = body
    expect(answer['links'].find { |link| link['rel'] == 'self' }['href']).to eq(document['id'])
    expect(answer['subject']).to eq("acct:#{document['webfinger']}")
  end
end
