# frozen_string_literal: true

require 'rails_helper'

# Pleroma・Akkomaは1つの投稿に絵文字リアクションをいくつも送るが、ふぁぼとして記録するのは最初の1つだけ。
# 記録していないリアクションの取り消しでは、記録したふぁぼを消さない
RSpec.describe 'Undoing one of several emoji reactions', type: :request do
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:remote) { create(:actor, :remote, domain: 'akkoma.example', ap_id: 'https://akkoma.example/users/fan') }
  let(:status) { create(:activity_pub_object, actor: owner, visibility: 'public') }
  let(:verifier) { instance_double(HttpSignatureVerifier, verify!: true) }

  def deliver(activity)
    signature = %(keyId="#{remote.ap_id}#main-key",algorithm="rsa-sha256",headers="(request-target) host date",signature="x")
    post '/inbox', params: { '@context' => 'https://www.w3.org/ns/activitystreams', 'actor' => remote.ap_id }.merge(activity).to_json,
                   headers: { 'Content-Type' => 'application/activity+json', 'Signature' => signature }
  end

  def react(id, emoji)
    deliver('id' => id, 'type' => 'EmojiReact', 'object' => status.ap_id, 'content' => emoji)
  end

  def undo(id, emoji)
    deliver('id' => "#{id}/undo", 'type' => 'Undo',
            'object' => { 'id' => id, 'type' => 'EmojiReact', 'actor' => remote.ap_id, 'object' => status.ap_id,
                          'content' => emoji })
  end

  before do
    allow(HttpSignatureVerifier).to receive(:new).and_return(verifier)
    react('https://akkoma.example/activities/thumbs', '👍')
    react('https://akkoma.example/activities/heart', '❤')
  end

  it 'keeps the recorded reaction when the other one is taken back' do
    undo('https://akkoma.example/activities/heart', '❤')

    expect(response).to have_http_status(:accepted)
    expect(Favourite.find_by(actor: remote, object: status)).to have_attributes(reaction: '👍')
  end

  it 'removes the favourite when the recorded reaction is taken back' do
    undo('https://akkoma.example/activities/thumbs', '👍')

    expect(Favourite.exists?(actor: remote, object: status)).to be(false)
  end
end
