# frozen_string_literal: true

require 'rails_helper'

# 共有inboxに届いたフォロー・ブロックの取り消しも反映する(Mastodonと同じ)
RSpec.describe 'Undo delivered to the shared inbox', type: :request do
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:remote) { create(:actor, :remote, domain: 'remote.example', ap_id: 'https://remote.example/users/alice') }
  let(:verifier) { instance_double(HttpSignatureVerifier, verify!: true) }

  before { allow(HttpSignatureVerifier).to receive(:new).and_return(verifier) }

  def undo(object)
    activity = { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => "#{remote.ap_id}/undo/#{SecureRandom.hex(4)}",
                 'type' => 'Undo', 'actor' => remote.ap_id, 'object' => object }
    signature = %(keyId="#{remote.ap_id}#main-key",algorithm="rsa-sha256",headers="(request-target) host date",signature="x")
    post '/inbox', params: activity.to_json,
                   headers: { 'Content-Type' => 'application/activity+json', 'Signature' => signature }
  end

  context 'with a follow from the remote account' do
    let!(:follow) do
      create(:follow, actor: remote, target_actor: owner, accepted: true,
                      follow_activity_ap_id: 'https://remote.example/follows/1')
    end

    it 'removes the follow when the Undo embeds the Follow' do
      undo({ 'id' => 'https://remote.example/follows/1', 'type' => 'Follow', 'actor' => remote.ap_id,
             'object' => owner.ap_id })

      expect(response).to have_http_status(:accepted)
      expect(Follow.exists?(follow.id)).to be(false)
    end

    it 'removes the follow when the Undo embeds a Follow with another id' do
      undo({ 'id' => 'https://remote.example/follows/other', 'type' => 'Follow', 'actor' => remote.ap_id,
             'object' => owner.ap_id })

      expect(Follow.exists?(follow.id)).to be(false)
    end

    it 'removes the follow when the Undo names the Follow only by its id' do
      undo('https://remote.example/follows/1')

      expect(Follow.exists?(follow.id)).to be(false)
    end
  end

  it 'removes the block when the Undo embeds the Block' do
    block = create(:block, actor: remote, target_actor: owner)

    undo({ 'id' => 'https://remote.example/blocks/1', 'type' => 'Block', 'actor' => remote.ap_id, 'object' => owner.ap_id })

    expect(Block.exists?(block.id)).to be(false)
  end

  it 'ignores an Undo Follow whose target is not a local account' do
    other_remote = create(:actor, :remote, domain: 'third.example', ap_id: 'https://third.example/users/bob')
    unrelated = create(:follow, actor: remote, target_actor: owner, accepted: true,
                                follow_activity_ap_id: 'https://remote.example/follows/2')

    undo({ 'id' => 'https://remote.example/follows/x', 'type' => 'Follow', 'actor' => remote.ap_id,
           'object' => other_remote.ap_id })

    expect(Follow.exists?(unrelated.id)).to be(true)
  end
end
