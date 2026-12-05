# frozen_string_literal: true

require 'rails_helper'

# 受け取ったプロフィールの更新(Update)のアバター・ヘッダーは、受信の処理の中では取りに行かず、ジョブで取り込む
RSpec.describe 'Profile updates that change the avatar and header', type: :request do
  include ActiveJob::TestHelper

  let(:remote) { create(:actor, :remote, display_name: 'Old name') }
  let(:verifier) { instance_double(HttpSignatureVerifier, verify!: true) }
  let(:headers) do
    { 'Content-Type' => 'application/activity+json',
      'Signature' => %(keyId="#{remote.ap_id}#main-key",algorithm="rsa-sha256",headers="(request-target) host date",signature="x") }
  end
  let(:update) do
    person = { 'id' => remote.ap_id, 'type' => 'Person', 'name' => 'New name', 'preferredUsername' => remote.username,
               'inbox' => remote.inbox_url,
               'icon' => { 'type' => 'Image', 'url' => 'https://remote.example.com/media/new-avatar.png' },
               'image' => { 'type' => 'Image', 'url' => 'https://remote.example.com/media/new-header.png' } }
    { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => "#{remote.ap_id}#updates/1", 'type' => 'Update',
      'actor' => remote.ap_id, 'object' => person }.to_json
  end

  before do
    allow(HttpSignatureVerifier).to receive(:new).and_return(verifier)
    allow_any_instance_of(ActorCreationService).to receive(:validate_url_for_ssrf!).and_return(true)
    allow(OutboundHttp).to receive(:get).and_raise(Errno::ECONNREFUSED)
  end

  %w[/inbox personal].each do |inbox|
    it "queues a job for the images instead of downloading them (#{inbox == '/inbox' ? 'shared' : 'personal'} inbox)" do
      path = inbox == '/inbox' ? '/inbox' : "/users/#{create(:actor).username}/inbox"

      expect { post path, params: update, headers: headers }
        .to have_enqueued_job(AttachRemoteActorImagesJob).with(remote.id)

      expect(response).to have_http_status(:accepted)
      expect(remote.reload.display_name).to eq('New name')
      expect(OutboundHttp).not_to have_received(:get)
    end
  end
end
