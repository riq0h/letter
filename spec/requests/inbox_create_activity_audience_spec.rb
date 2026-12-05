# frozen_string_literal: true

require 'rails_helper'

# 投稿(object)に宛先(to・cc)が無いCreateは、活動(Create)の宛先で公開範囲を決める
# (MastodonのActivityPub::Parser::StatusParser#audience_to・audience_cc と同じ)
RSpec.describe 'The audience of a Create whose post does not list one', type: :request do
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:remote) { create(:actor, :remote, domain: 'remote.example', ap_id: 'https://remote.example/users/alice') }
  let(:verifier) { instance_double(HttpSignatureVerifier, verify!: true) }
  let(:public_collection) { 'https://www.w3.org/ns/activitystreams#Public' }

  before do
    allow(HttpSignatureVerifier).to receive(:new).and_return(verifier)
    create(:follow, actor: owner, target_actor: remote, accepted: true)
  end

  def deliver_create(object, audience)
    activity = { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => "#{object['id']}/activity",
                 'type' => 'Create', 'actor' => remote.ap_id, 'object' => object }.merge(audience)
    signature = %(keyId="#{remote.ap_id}#main-key",algorithm="rsa-sha256",headers="(request-target) host date",signature="x")
    post '/inbox', params: activity.to_json, headers: { 'Content-Type' => 'application/activity+json', 'Signature' => signature }
  end

  def note(id, **audience)
    { 'id' => id, 'type' => 'Note', 'attributedTo' => remote.ap_id, 'content' => '<p>hello</p>',
      'published' => Time.current.iso8601 }.merge(audience.transform_keys(&:to_s))
  end

  it 'reads the audience of the Create when the post has none' do
    deliver_create(note('https://remote.example/notes/1'), 'to' => [public_collection], 'cc' => ["#{remote.ap_id}/followers"])

    expect(response).to have_http_status(:accepted)
    expect(ActivityPubObject.find_by(ap_id: 'https://remote.example/notes/1')&.visibility).to eq('public')
  end

  it 'reads only the missing part from the Create' do
    deliver_create(note('https://remote.example/notes/2', to: ["#{remote.ap_id}/followers"]), 'cc' => [public_collection])

    expect(ActivityPubObject.find_by(ap_id: 'https://remote.example/notes/2')&.visibility).to eq('unlisted')
  end

  it 'keeps the audience of the post when it has one' do
    deliver_create(note('https://remote.example/notes/3', to: ["#{remote.ap_id}/followers"]), 'to' => [public_collection])

    expect(ActivityPubObject.find_by(ap_id: 'https://remote.example/notes/3')&.visibility).to eq('private')
  end
end
