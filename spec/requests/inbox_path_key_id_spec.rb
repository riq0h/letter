# frozen_string_literal: true

require 'rails_helper'

# keyId が「アクターのURI/main-key」のようなパスのサーバ(GoToSocialなど)からの活動も、本人のものとして受け取る
RSpec.describe 'Signatures whose keyId is a path under the actor', type: :request do
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:alice_uri) { 'https://gts.example/users/alice' }
  let(:key_id) { "#{alice_uri}/main-key" }
  let(:alice_document) do
    { 'id' => alice_uri, 'type' => 'Person', 'publicKey' => { 'id' => key_id, 'owner' => alice_uri, 'publicKeyPem' => 'x' } }
  end
  let(:verifier) { instance_double(HttpSignatureVerifier, verify!: true) }
  let(:follow) do
    { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => "#{alice_uri}/follows/1", 'type' => 'Follow',
      'actor' => alice_uri, 'object' => owner.ap_id }
  end

  before do
    allow(HttpSignatureVerifier).to receive(:new).and_return(verifier)
    allow(ActivityPubHttpClient).to receive(:fetch_verified!).and_return(nil)
  end

  def deliver(activity, key:)
    signature = %(keyId="#{key}",algorithm="rsa-sha256",headers="(request-target) host date",signature="x")
    post "/users/#{owner.username}/inbox", params: activity.to_json,
                                           headers: { 'Content-Type' => 'application/activity+json', 'Signature' => signature }
  end

  context 'when the actor is known' do
    let!(:alice) do
      create(:actor, :remote, domain: 'gts.example', ap_id: alice_uri, raw_data: alice_document.to_json)
    end

    it 'treats the activity as the actor\'s own' do
      deliver(follow, key: key_id)

      expect(response).to have_http_status(:accepted)
      expect(verifier).to have_received(:verify!).with(alice_uri)
      expect(Follow.exists?(actor: alice, target_actor: owner)).to be(true)
    end

    it 'still treats a key of another account on the same server as forwarded' do
      deliver(follow, key: 'https://gts.example/users/bob/main-key')

      expect(verifier).to have_received(:verify!).with('https://gts.example/users/bob/main-key')
      expect(Follow.exists?(actor: alice, target_actor: owner)).to be(false)
    end
  end

  context 'when the actor is not known yet' do
    before do
      allow_any_instance_of(ActorFetcher).to receive(:fetch_and_create) do
        create(:actor, :remote, domain: 'gts.example', ap_id: alice_uri)
      end
    end

    it 'checks the key against the fetched actor document and treats the activity as the actor\'s own' do
      allow(ActivityPubHttpClient).to receive(:fetch_verified!).with(alice_uri).and_return(alice_document)

      deliver(follow, key: key_id)

      expect(response).to have_http_status(:accepted)
      expect(verifier).to have_received(:verify!).with(alice_uri)
      expect(Follow.exists?(actor: Actor.find_by(ap_id: alice_uri), target_actor: owner)).to be(true)
    end

    it 'treats the activity as forwarded when the fetched actor document names another key' do
      other_key = alice_document.merge('publicKey' => alice_document['publicKey'].merge('id' => "#{alice_uri}/other-key"))
      allow(ActivityPubHttpClient).to receive(:fetch_verified!).with(alice_uri).and_return(other_key)

      deliver(follow, key: key_id)

      expect(Follow.exists?(target_actor: owner)).to be(false)
    end
  end
end
