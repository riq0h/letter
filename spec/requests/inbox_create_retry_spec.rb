# frozen_string_literal: true

require 'rails_helper'

# 受信したCreateをロックの競合で取り込めなかったときは、5xxを返して相手に送り直してもらう
RSpec.describe 'Create activities that could not be saved', type: :request do
  let(:remote) { create(:actor, :remote) }
  let!(:local_actor) { create(:actor) }
  let(:verifier) { instance_double(HttpSignatureVerifier, verify!: true) }
  let(:note_id) { "#{remote.ap_id}/statuses/1" }
  let(:headers) do
    { 'Content-Type' => 'application/activity+json',
      'Signature' => %(keyId="#{remote.ap_id}#main-key",algorithm="rsa-sha256",headers="(request-target) host date",signature="x") }
  end
  let(:body) do
    { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => "#{remote.ap_id}/activities/1",
      'type' => 'Create', 'actor' => remote.ap_id,
      'object' => { 'id' => note_id, 'type' => 'Note', 'attributedTo' => remote.ap_id, 'content' => '<p>Hello</p>',
                    'published' => Time.current.iso8601, 'to' => ['https://www.w3.org/ns/activitystreams#Public'],
                    'attachment' => [{ 'type' => 'Document', 'mediaType' => 'image/png',
                                       'url' => 'https://remote.example/media/1.png' }] } }.to_json
  end

  before do
    allow(HttpSignatureVerifier).to receive(:new).and_return(verifier)
    # 共有inboxに届いた投稿は、フォローしている相手のものなど、こちらと関わりのあるものだけを保存する
    create(:follow, :accepted, actor: local_actor, target_actor: remote)
  end

  it 'answers 503 and keeps nothing while the database is locked, and takes the post in when it is sent again' do
    allow(MediaAttachment).to receive(:create!)
      .and_raise(ActiveRecord::StatementInvalid.new('SQLite3::BusyException: database is locked'))

    %W[/users/#{local_actor.username}/inbox /inbox].each do |path|
      post path, params: body, headers: headers
      expect(response).to have_http_status(:service_unavailable)
      expect(ActivityPubObject.where(ap_id: note_id)).not_to exist
    end

    allow(MediaAttachment).to receive(:create!).and_call_original
    post '/inbox', params: body, headers: headers

    expect(response).to have_http_status(:accepted)
    expect(ActivityPubObject.find_by(ap_id: note_id).media_attachments.count).to eq(1)
  end
end
