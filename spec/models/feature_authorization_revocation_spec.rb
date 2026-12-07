# frozen_string_literal: true

require 'rails_helper'

# コレクションに載ることへの同意を、ブロックで取り消す。取り消しは、同意の証明の削除(Delete)として
# コレクションの持ち主のサーバに伝える(MastodonのBlockServiceとRevokeCollectionItemServiceと同じ)
RSpec.describe 'Revoking a feature authorization', type: :model do
  include ActiveJob::TestHelper

  let(:owner) { create(:actor) }
  let(:curator) { create(:actor, :remote) }
  let(:collection_uri) { 'https://remote.example.com/ap/users/1/collections/7' }
  let(:sender) { instance_double(ActivitySender) }
  let(:sent) { [] }
  let!(:authorization) do
    FeatureAuthorization.grant!(actor: owner, collection_owner: curator, collection_uri: collection_uri,
                                request_uri: "#{curator.ap_id}/feature_requests/1")
  end

  def deletes
    sent.select { |delivery| delivery[:activity]['type'] == 'Delete' }
  end

  before do
    allow(ActivitySender).to receive(:new).and_return(sender)
    allow(sender).to receive(:send_activity) { |**args| sent << args and { success: true, code: 202 } }
  end

  it 'tells the collection owner when the owner blocks them' do
    perform_enqueued_jobs { create(:block, actor: owner, target_actor: curator) }

    expect(FeatureAuthorization.count).to eq(0)
    expect(deletes.size).to eq(1)
    expect(deletes.first[:target_inbox]).to eq(curator.inbox_url)
    expect(deletes.first[:activity]).to include(
      'id' => "#{authorization.ap_id}#delete", 'actor' => owner.ap_id,
      'to' => ['https://www.w3.org/ns/activitystreams#Public'],
      'object' => { 'id' => authorization.ap_id, 'type' => 'FeatureAuthorization',
                    'interactingObject' => collection_uri, 'interactionTarget' => owner.ap_id }
    )
  end

  it 'tells the collection owner when the owner blocks their domain' do
    perform_enqueued_jobs { owner.domain_blocks.create!(domain: curator.domain) }

    expect(FeatureAuthorization.count).to eq(0)
    expect(deletes.map { |delivery| delivery[:activity]['id'] }).to eq(["#{authorization.ap_id}#delete"])
  end

  it 'keeps authorizations given to people the owner did not block' do
    other = create(:actor, :remote, domain: 'other.example', ap_id: 'https://other.example/users/someone',
                                    inbox_url: 'https://other.example/users/someone/inbox')

    perform_enqueued_jobs { create(:block, actor: owner, target_actor: other) }

    expect(FeatureAuthorization.count).to eq(1)
    expect(deletes).to be_empty
  end

  it 'only forgets the authorization when the collection owner blocks the owner' do
    perform_enqueued_jobs { create(:block, actor: curator, target_actor: owner) }

    expect(FeatureAuthorization.count).to eq(0)
    expect(sent).to be_empty
  end

  it 'forgets the authorization when the account of the collection owner is deleted' do
    DeleteRemoteActorJob.perform_now(curator.id)

    expect(Actor.exists?(curator.id)).to be(false)
    expect(FeatureAuthorization.count).to eq(0)
    expect(sent).to be_empty
  end

  it 'does not deliver a delayed Accept after the authorization is revoked' do
    accept = { 'id' => "#{owner.ap_id}#accepts/feature_requests/#{authorization.id}", 'type' => 'Accept',
               'actor' => owner.ap_id, 'to' => curator.ap_id, 'object' => authorization.request_uri,
               'result' => authorization.ap_id }
    authorization.destroy!

    RedeliverActivityJob.perform_now(accept, curator.inbox_url, owner.id, 1)

    expect(sent).to be_empty
  end
end
