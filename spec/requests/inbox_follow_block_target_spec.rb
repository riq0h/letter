# frozen_string_literal: true

require 'rails_helper'

# Follow・Blockは、相手(object)がこちらのユーザで、届いたinboxの宛先と同じときだけ受け付ける
# (Mastodonも object のアカウントを相手にし、こちらのユーザでなければ何もしない)
RSpec.describe 'Follow and Block naming someone other than the inbox owner', type: :request do
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:remote) { create(:actor, :remote, domain: 'remote.example', ap_id: 'https://remote.example/users/alice') }
  let(:verifier) { instance_double(HttpSignatureVerifier, verify!: true) }

  before { allow(HttpSignatureVerifier).to receive(:new).and_return(verifier) }

  def deliver(type, object, inbox: "/users/#{owner.username}/inbox")
    activity = { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => "#{remote.ap_id}##{type.downcase}s/#{SecureRandom.hex(4)}",
                 'type' => type, 'actor' => remote.ap_id, 'object' => object }
    signature = %(keyId="#{remote.ap_id}#main-key",algorithm="rsa-sha256",headers="(request-target) host date",signature="x")
    post inbox, params: activity.to_json, headers: { 'Content-Type' => 'application/activity+json', 'Signature' => signature }
  end

  describe 'Block' do
    before do
      create(:follow, actor: owner, target_actor: remote, accepted: true)
      create(:follow, actor: remote, target_actor: owner, accepted: true)
    end

    it 'ignores a Block of another account that arrives at the personal inbox, keeping both follows' do
      deliver('Block', 'https://elsewhere.example/users/bob')

      expect(response).to have_http_status(:accepted)
      expect(Block.exists?(actor: remote, target_actor: owner)).to be(false)
      expect(Follow.exists?(actor: owner, target_actor: remote)).to be(true)
      expect(Follow.exists?(actor: remote, target_actor: owner)).to be(true)
    end

    it 'blocks when the Block names the owner of the inbox' do
      deliver('Block', owner.ap_id)

      expect(response).to have_http_status(:accepted)
      expect(Block.exists?(actor: remote, target_actor: owner)).to be(true)
      expect(Follow.exists?(actor: remote, target_actor: owner)).to be(false)
    end
  end

  describe 'Follow' do
    it 'ignores a Follow of another account that arrives at the personal inbox' do
      deliver('Follow', 'https://elsewhere.example/users/bob')

      expect(response).to have_http_status(:accepted)
      expect(Follow.exists?(actor: remote)).to be(false)
      expect(Notification.where(account: owner)).to be_empty
    end

    it 'accepts a Follow whose object is the followed account written out' do
      deliver('Follow', { 'id' => owner.ap_id, 'type' => 'Person' }, inbox: '/inbox')

      expect(response).to have_http_status(:accepted)
      expect(Follow.find_by(actor: remote, target_actor: owner)).to be_accepted
    end

    it 'ignores a Follow of an account on another server that arrives at the shared inbox' do
      other = create(:actor, :remote, domain: 'other.example', ap_id: 'https://other.example/users/carol')

      deliver('Follow', other.ap_id, inbox: '/inbox')

      expect(response).to have_http_status(:accepted)
      expect(Follow.exists?(actor: remote, target_actor: other)).to be(false)
      expect(Notification.where(account: other)).to be_empty
    end
  end
end
