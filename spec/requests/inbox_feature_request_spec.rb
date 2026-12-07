# frozen_string_literal: true

require 'rails_helper'

# 他サーバの人のコレクション(Mastodon 4.6のCollections、FEP-7aa9)に載ることについて、inboxに届く活動と、
# 同意の証明(FeatureAuthorization)・アクターの文書
RSpec.describe 'Being featured in collections on other servers', type: :request do
  include ActiveJob::TestHelper

  let(:owner) { create(:actor, username: 'owner', discoverable: true, manually_approves_followers: false) }
  let(:curator) { create(:actor, :remote) }
  let(:collection_uri) { 'https://remote.example.com/ap/users/1/collections/7' }
  let(:item_uri) { 'https://remote.example.com/ap/users/1/collection_items/42' }
  let(:verifier) { instance_double(HttpSignatureVerifier, verify!: true) }
  let(:headers) do
    { 'Content-Type' => 'application/activity+json',
      'Signature' => %(keyId="#{curator.ap_id}#main-key",algorithm="rsa-sha256",headers="(request-target) host date",signature="x") }
  end
  let(:authorization) do
    FeatureAuthorization.grant!(actor: owner, collection_owner: curator, collection_uri: collection_uri,
                                request_uri: "#{curator.ap_id}/feature_requests/1")
  end

  # Mastodonは、コレクションの変更(Add・Remove)を共有のinboxに配る。Addは載った人にも届くが、
  # 項目のRemoveは外したあとに宛先を集めるので、持ち主のフォロワーなどにしか届かないことがある
  def deliver(type, object, extra = {})
    activity = { '@context' => 'https://www.w3.org/ns/activitystreams', 'type' => type, 'actor' => curator.ap_id,
                 'object' => object }.merge(extra)
    post '/inbox', params: activity.to_json, headers: headers
  end

  # Mastodonが、承認を受け取ったあとでコレクションの読者に配るAdd
  def deliver_add(featured: owner.ap_id, id: item_uri)
    deliver('Add', { 'id' => id, 'type' => 'FeaturedItem', 'featuredObject' => featured,
                     'featureAuthorization' => authorization.ap_id }, 'target' => collection_uri)
  end

  # activity+json の応答は parsed_body では読まれないので、明示的に読む
  def body
    JSON.parse(response.body) # rubocop:disable Rails/ResponseParsedBody
  end

  before { allow(HttpSignatureVerifier).to receive(:new).and_return(verifier) }

  describe 'a FeatureRequest' do
    let(:request_activity) do
      { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => "#{curator.ap_id}/feature_requests/1",
        'type' => 'FeatureRequest', 'actor' => curator.ap_id, 'object' => owner.ap_id, 'instrument' => collection_uri }
    end
    let(:expected_request) do
      { 'id' => "#{curator.ap_id}/feature_requests/1", 'object' => owner.ap_id, 'instrument' => collection_uri }
    end

    it 'is answered in the background' do
      expect { post "/users/#{owner.username}/inbox", params: request_activity.to_json, headers: headers }
        .to have_enqueued_job(ProcessFeatureRequestJob).with(expected_request, curator.id)

      expect(response).to have_http_status(:accepted)
    end

    it 'is answered when it arrives at the shared inbox' do
      expect { post '/inbox', params: request_activity.to_json, headers: headers }
        .to have_enqueued_job(ProcessFeatureRequestJob).with(expected_request, curator.id)

      expect(response).to have_http_status(:accepted)
    end

    # ブロックしている相手の依頼も受け取って拒否を返す。inboxで403にすると、相手の側では項目が承認待ちのまま残る
    context 'when the owner blocks the requester' do
      let(:sent) { [] }

      before do
        activity_sender = instance_double(ActivitySender)
        allow(ActivitySender).to receive(:new).and_return(activity_sender)
        allow(activity_sender).to receive(:send_activity) { |**args| sent << args and { success: true, code: 202 } }
        allow(ActivityPubHttpClient).to receive(:fetch_verified!).with(collection_uri, signing_actor: owner).and_return(
          { 'id' => collection_uri, 'type' => 'FeaturedCollection', 'attributedTo' => curator.ap_id }
        )
      end

      def answers_to(path)
        perform_enqueued_jobs(only: ProcessFeatureRequestJob) do
          post path, params: request_activity.to_json, headers: headers
        end
        sent.map { |delivery| delivery[:activity]['type'] }
      end

      it 'rejects a request from a blocked account' do
        create(:block, actor: owner, target_actor: curator)

        expect(answers_to("/users/#{owner.username}/inbox")).to eq(['Reject'])
        expect(response).to have_http_status(:accepted)
        expect(sent.first[:target_inbox]).to eq(curator.inbox_url)
        expect(FeatureAuthorization.count).to eq(0)
      end

      it 'rejects a request from a blocked domain that arrives at the shared inbox' do
        owner.domain_blocks.create!(domain: curator.domain)

        expect(answers_to('/inbox')).to eq(['Reject'])
        expect(response).to have_http_status(:accepted)
        expect(FeatureAuthorization.count).to eq(0)
      end
    end
  end

  describe 'the authorization document' do
    it 'is served with the items Mastodon checks' do
      get URI(authorization.ap_id).path, headers: { 'Accept' => 'application/activity+json' }

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq('application/activity+json')
      expect(body).to include('id' => authorization.ap_id, 'type' => 'FeatureAuthorization',
                              'interactingObject' => collection_uri, 'interactionTarget' => owner.ap_id)
      expect(body['@context']).to include('https://www.w3.org/ns/activitystreams')
    end

    it 'is gone once the authorization is revoked' do
      path = URI(authorization.ap_id).path
      authorization.revoke!

      get path, headers: { 'Accept' => 'application/activity+json' }

      expect(response).to have_http_status(:not_found)
    end
  end

  describe 'removal by the collection owner' do
    it 'forgets the authorization when the item is removed from the collection' do
      deliver_add
      deliver('Remove', item_uri, 'target' => collection_uri)

      expect(response).to have_http_status(:accepted)
      expect(FeatureAuthorization.count).to eq(0)
    end

    it 'keeps the authorization when another item is removed from the same collection' do
      deliver_add
      deliver('Remove', 'https://remote.example.com/ap/users/1/collection_items/43', 'target' => collection_uri)

      expect(FeatureAuthorization.count).to eq(1)
    end

    it 'does not take the item of another account in the collection for its own' do
      deliver_add(featured: 'https://third.example/users/someone')
      deliver('Remove', item_uri, 'target' => collection_uri)

      expect(FeatureAuthorization.count).to eq(1)
    end

    it 'forgets the authorization when the collection is removed' do
      authorization
      deliver('Remove', collection_uri, 'target' => "#{curator.ap_id}/featured_collections")

      expect(FeatureAuthorization.count).to eq(0)
    end

    it 'forgets the authorization when the collection is deleted' do
      authorization
      deliver('Delete', { 'id' => collection_uri, 'type' => 'Tombstone' })

      expect(response).to have_http_status(:accepted)
      expect(FeatureAuthorization.count).to eq(0)
    end

    it 'keeps the authorization when someone other than the collection owner removes the collection' do
      authorization
      other = create(:actor, :remote)
      activity = { '@context' => 'https://www.w3.org/ns/activitystreams', 'type' => 'Remove', 'actor' => other.ap_id,
                   'object' => collection_uri, 'target' => "#{other.ap_id}/featured_collections" }
      other_headers = headers.merge('Signature' => headers['Signature'].sub(curator.ap_id, other.ap_id))

      post "/users/#{owner.username}/inbox", params: activity.to_json, headers: other_headers

      expect(FeatureAuthorization.count).to eq(1)
    end
  end

  describe 'the actor document' do
    def can_feature
      get "/users/#{owner.username}", headers: { 'Accept' => 'application/activity+json' }
      body.dig('interactionPolicy', 'canFeature')
    end

    it 'lets anyone feature a discoverable account' do
      expect(can_feature).to eq('automaticApproval' => ['https://www.w3.org/ns/activitystreams#Public'])
    end

    it 'lets only followers feature a discoverable account that approves followers by hand' do
      owner.update!(manually_approves_followers: true)

      expect(can_feature).to eq('automaticApproval' => [owner.followers_url])
    end

    it 'lets nobody feature an account that does not want to be discovered' do
      owner.update!(discoverable: false)

      expect(can_feature).to eq('automaticApproval' => [owner.ap_id])
    end

    it 'defines the terms of the policy in @context' do
      get "/users/#{owner.username}", headers: { 'Accept' => 'application/activity+json' }

      expect(body['@context'].grep(Hash).reduce({}, :merge)).to include(
        'interactionPolicy' => { '@id' => 'gts:interactionPolicy', '@type' => '@id' },
        'canFeature' => { '@id' => 'https://w3id.org/fep/7aa9#canFeature', '@type' => '@id' },
        'automaticApproval' => { '@id' => 'gts:automaticApproval', '@type' => '@id' }
      )
    end
  end
end
