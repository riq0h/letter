# frozen_string_literal: true

require 'rails_helper'

# 他サーバの人が、このサーバのアカウントを自分のコレクションに載せたいという依頼(FEP-7aa9のFeatureRequest)への応答
RSpec.describe ProcessFeatureRequestJob do
  let(:owner) { create(:actor, discoverable: true, manually_approves_followers: false) }
  let(:requester) { create(:actor, :remote) }
  let(:collection_uri) { 'https://remote.example.com/ap/users/1/collections/7' }
  let(:sender) { instance_double(ActivitySender) }
  let(:sent) { [] }

  def collection(attributed_to: requester.ap_id)
    { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => collection_uri, 'type' => 'FeaturedCollection',
      'attributedTo' => attributed_to, 'name' => 'People to follow', 'totalItems' => 0, 'orderedItems' => [] }
  end

  def request(id: "#{requester.ap_id}/feature_requests/1")
    { 'id' => id, 'object' => owner.ap_id, 'instrument' => collection_uri }
  end

  def answer
    sent.first&.fetch(:activity)
  end

  before do
    allow(ActivitySender).to receive(:new).and_return(sender)
    allow(sender).to receive(:send_activity) { |**args| sent << args and { success: true, code: 202 } }
    allow(ActivityPubHttpClient).to receive(:fetch_verified!).with(collection_uri, signing_actor: owner).and_return(collection)
  end

  it 'accepts the request with an authorization the collection owner can verify' do
    described_class.perform_now(request, requester.id)

    expect(sent.size).to eq(1)
    expect(sent.first[:target_inbox]).to eq(requester.inbox_url)
    expect(sent.first[:signing_actor]).to eq(owner)
    expect(answer).to include('type' => 'Accept', 'actor' => owner.ap_id, 'to' => requester.ap_id,
                              'object' => "#{requester.ap_id}/feature_requests/1")
    expect(answer['id']).to start_with("#{owner.ap_id}#accepts/feature_requests/")
    # Mastodonは、resultのホストが承認した人と同じであることを確かめる
    expect(URI(answer['result']).host).to eq(URI(owner.ap_id).host)

    authorization = FeatureAuthorization.find_by!(ap_id: answer['result'])
    expect(authorization).to have_attributes(actor: owner, collection_owner: requester, collection_uri: collection_uri)
  end

  it 'keeps the collection and tells the owner they were added to it' do
    described_class.perform_now(request, requester.id)

    collection = Collection.find_by!(uri: collection_uri)
    expect(collection).to have_attributes(account: requester, name: 'People to follow')
    expect(FeatureAuthorization.find_by!(ap_id: answer['result']).collection).to eq(collection)
    expect(Notification.where(account: owner).pluck(:notification_type, :from_account_id))
      .to eq([['added_to_collection', requester.id]])
  end

  it 'tells the owner only once about a repeated request for the same collection' do
    described_class.perform_now(request, requester.id)
    described_class.perform_now(request(id: "#{requester.ap_id}/feature_requests/2"), requester.id)

    expect(Notification.where(account: owner, notification_type: 'added_to_collection').count).to eq(1)
    expect(ActivityPubHttpClient).to have_received(:fetch_verified!).once
  end

  it 'does not keep the collection when the request is rejected' do
    owner.update!(discoverable: false)

    described_class.perform_now(request, requester.id)

    expect(Collection.count).to eq(0)
    expect(Notification.count).to eq(0)
  end

  it 'rejects the request when the owner does not want to be discovered' do
    owner.update!(discoverable: false)

    described_class.perform_now(request, requester.id)

    expect(answer).to include('type' => 'Reject', 'actor' => owner.ap_id, 'to' => requester.ap_id,
                              'object' => "#{requester.ap_id}/feature_requests/1")
    expect(answer).not_to have_key('result')
    expect(FeatureAuthorization.count).to eq(0)
  end

  context 'when the owner approves followers by hand' do
    before { owner.update!(manually_approves_followers: true) }

    it 'rejects a request from someone who does not follow the owner' do
      create(:follow, actor: requester, target_actor: owner, accepted: false)

      described_class.perform_now(request, requester.id)

      expect(answer['type']).to eq('Reject')
      expect(FeatureAuthorization.count).to eq(0)
    end

    it 'accepts a request from a follower' do
      create(:follow, actor: requester, target_actor: owner, accepted: true)

      described_class.perform_now(request, requester.id)

      expect(answer['type']).to eq('Accept')
    end
  end

  it 'rejects a request from a domain the owner blocks' do
    owner.domain_blocks.create!(domain: requester.domain)

    described_class.perform_now(request, requester.id)

    expect(answer['type']).to eq('Reject')
    expect(FeatureAuthorization.count).to eq(0)
  end

  it 'rejects a request from someone who blocks the owner' do
    create(:block, actor: requester, target_actor: owner)

    described_class.perform_now(request, requester.id)

    expect(answer['type']).to eq('Reject')
  end

  it 'does not answer when the collection belongs to someone else' do
    other = create(:actor, :remote)
    allow(ActivityPubHttpClient).to receive(:fetch_verified!).and_return(collection(attributed_to: other.ap_id))

    described_class.perform_now(request, requester.id)

    expect(sent).to be_empty
    expect(FeatureAuthorization.count).to eq(0)
  end

  it 'does not reject a request for a collection that is not the requester own' do
    owner.update!(discoverable: false)
    allow(ActivityPubHttpClient).to receive(:fetch_verified!).and_return(collection(attributed_to: create(:actor, :remote).ap_id))

    described_class.perform_now(request, requester.id)

    expect(sent).to be_empty
  end

  it 'does not answer when the collection cannot be fetched' do
    allow(ActivityPubHttpClient).to receive(:fetch_verified!).and_return(nil)

    described_class.perform_now(request, requester.id)

    expect(sent).to be_empty
    expect(FeatureAuthorization.count).to eq(0)
  end

  it 'does not answer a request whose id is on another server than its sender' do
    described_class.perform_now(request(id: 'https://elsewhere.example/feature_requests/1'), requester.id)

    expect(sent).to be_empty
    expect(FeatureAuthorization.count).to eq(0)
  end

  it 'tries again later when the collection owner server is temporarily down' do
    allow(ActivityPubHttpClient).to receive(:fetch_verified!).and_raise(ActivityPubHttpClient::TemporaryFailure, 'HTTP 503')

    expect { described_class.perform_now(request, requester.id) }.to have_enqueued_job(described_class)
    expect(sent).to be_empty
  end

  it 'answers a repeated request for the same collection with the same authorization' do
    described_class.perform_now(request, requester.id)
    described_class.perform_now(request(id: "#{requester.ap_id}/feature_requests/2"), requester.id)

    expect(sent.map { |delivery| delivery[:activity]['type'] }).to eq(%w[Accept Accept])
    expect(sent.map { |delivery| delivery[:activity]['result'] }.uniq.size).to eq(1)
    # 答えのidで重複を除く実装に、2回目の承認を捨てられないように
    expect(sent.map { |delivery| delivery[:activity]['id'] }.uniq.size).to eq(2)
    expect(sent.last[:activity]['object']).to eq("#{requester.ap_id}/feature_requests/2")
    expect(FeatureAuthorization.count).to eq(1)
  end

  it 'rejects a repeated request after the owner stops being discoverable, and withdraws the earlier authorization' do
    described_class.perform_now(request, requester.id)
    authorization_uri = answer['result']
    owner.update!(discoverable: false)

    described_class.perform_now(request(id: "#{requester.ap_id}/feature_requests/2"), requester.id)

    expect(sent.last[:activity]['type']).to eq('Reject')
    expect(FeatureAuthorization.exists?(ap_id: authorization_uri)).to be(false)
    expect(Collection.count).to eq(0)
    expect(Notification.count).to eq(0)
  end
end
