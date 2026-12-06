# frozen_string_literal: true

require 'rails_helper'

# 他サーバからinboxへの配送を、署名の検証を差し替えずに通す。
# リクエストのパス・ヘッダー・本文が検証に正しく渡り、署名の合わない配送とブロックした相手の配送が捨てられること
RSpec.describe 'Signed deliveries to the inbox', type: :request do
  let!(:owner) { create(:actor, username: 'owner', local: true) }
  let(:sender_and_key) { remote_actor_with_key(username: 'mika', domain: 'friend.example', ap_id: 'https://friend.example/users/mika') }
  let(:sender) { sender_and_key.first }
  let(:key) { sender_and_key.last }
  let(:note_id) { 'https://friend.example/notes/1' }
  let(:create_note) do
    { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => "#{note_id}/activity", 'type' => 'Create',
      'actor' => sender.ap_id, 'to' => ['https://www.w3.org/ns/activitystreams#Public'], 'cc' => [owner.ap_id],
      'object' => { 'id' => note_id, 'type' => 'Note', 'attributedTo' => sender.ap_id, 'content' => '<p>Good morning</p>',
                    'published' => Time.now.utc.iso8601, 'to' => ['https://www.w3.org/ns/activitystreams#Public'],
                    'cc' => [owner.ap_id], 'tag' => [{ 'type' => 'Mention', 'href' => owner.ap_id, 'name' => '@owner' }] } }
  end

  def stored_note
    ActivityPubObject.find_by(ap_id: note_id)
  end

  it 'takes in a delivery signed by its author, at the shared inbox and at the personal inbox' do
    deliver_signed(create_note, from: sender, key: key)

    expect(response).to have_http_status(:accepted)
    expect(stored_note).to have_attributes(actor: sender, visibility: 'public')

    follow = { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => 'https://friend.example/follows/1',
               'type' => 'Follow', 'actor' => sender.ap_id, 'object' => owner.ap_id }
    deliver_signed(follow, from: sender, key: key, to: '/users/owner/inbox')

    expect(response).to have_http_status(:accepted)
    expect(Follow.exists?(actor: sender, target_actor: owner)).to be(true)
  end

  it 'takes in a delivery signed in the RFC 9421 form' do
    body = create_note.to_json

    post '/inbox', params: body, headers: rfc9421_headers(path: '/inbox', body: body, actor: sender, key: key)

    expect(response).to have_http_status(:accepted)
    expect(stored_note).to be_present
  end

  it 'refuses a delivery without a signature' do
    post '/inbox', params: create_note.to_json, headers: { 'Content-Type' => 'application/activity+json' }

    expect(response).to have_http_status(:unauthorized)
    expect(stored_note).to be_nil
  end

  it 'refuses a body that was changed after it was signed' do
    forged = create_note.deep_merge('object' => { 'content' => '<p>Changed on the way</p>' }).to_json

    post '/inbox', params: forged,
                   headers: cavage_headers(path: '/inbox', body: forged, sign_body: create_note.to_json, actor: sender, key: key)

    expect(response).to have_http_status(:unauthorized)
    expect(stored_note).to be_nil
  end

  it 'refuses a signature that was made for another inbox' do
    body = create_note.to_json

    post '/inbox', params: body,
                   headers: cavage_headers(path: '/inbox', sign_path: '/users/someone-else/inbox', body: body, actor: sender, key: key)

    expect(response).to have_http_status(:unauthorized)
    expect(stored_note).to be_nil
  end

  it 'refuses a delivery signed with a key that is not the author\'s' do
    deliver_signed(create_note, from: sender, key: OpenSSL::PKey::RSA.new(2048))

    expect(response).to have_http_status(:unauthorized)
    expect(stored_note).to be_nil
  end

  it 'refuses a signature that is too old' do
    deliver_signed(create_note, from: sender, key: key, date: 2.days.ago)

    expect(response).to have_http_status(:unauthorized)
    expect(stored_note).to be_nil
  end

  it 'drops a correctly signed delivery to the inbox of someone who blocks the author' do
    create(:block, actor: owner, target_actor: sender)

    deliver_signed(create_note, from: sender, key: key, to: '/users/owner/inbox')

    expect(response).to have_http_status(:forbidden)
    expect(stored_note).to be_nil
  end

  it 'drops a correctly signed delivery from a server the owner blocks' do
    create(:domain_block, actor: owner, domain: 'friend.example')

    deliver_signed(create_note, from: sender, key: key, to: '/users/owner/inbox')

    expect(response).to have_http_status(:forbidden)
    expect(stored_note).to be_nil
  end
end
