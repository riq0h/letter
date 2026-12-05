# frozen_string_literal: true

require 'rails_helper'
require 'vips'

# 他サーバのアカウントのアバター・ヘッダーは、受信の処理の中ではなくジョブで、
# その時点のアカウントの文書(raw_data)から大きさの上限付きで取り込む
RSpec.describe AttachRemoteActorImagesJob do
  include ActiveJob::TestHelper

  let(:avatar_url) { 'https://remote.example.com/media/avatar-2.jpg' }
  let(:header_url) { 'https://remote.example.com/media/header-2.jpg' }
  let(:actor) do
    create(:actor, :remote, raw_data: { 'id' => 'https://remote.example.com/users/alice', 'type' => 'Person',
                                        'icon' => { 'type' => 'Image', 'url' => avatar_url },
                                        'image' => { 'type' => 'Image', 'url' => header_url } }.to_json)
  end
  let(:jpeg_bytes) { Vips::Image.black(20, 20).write_to_buffer('.jpg') }
  let(:requested) { [] }

  # 画像のサーバの代わり。URLごとに [Content-Length, 本文の断片の並び] か、転送先のURL(文字列)を返す
  def serve_images(responses)
    http = instance_double(Net::HTTP)
    allow(http).to receive(:request) do |request, &block|
      requested << request.uri.to_s
      block.call(image_response(responses.fetch(request.uri.to_s)))
    end
    allow(Net::HTTP).to receive(:start).and_yield(http)
  end

  def image_response(served)
    if served.is_a?(String)
      response = Net::HTTPFound.new('1.1', '302', 'Found')
      response['location'] = served
      return response
    end

    length, chunks = served
    response = Net::HTTPOK.new('1.1', '200', 'OK')
    response['content-type'] = 'image/jpeg'
    response['content-length'] = length.to_s if length
    allow(response).to receive(:read_body) { |&reader| chunks.each { |chunk| reader.call(chunk) } }
    response
  end

  before do
    allow_any_instance_of(ActorCreationService).to receive(:validate_url_for_ssrf!).and_return(true)
  end

  it 'attaches the avatar and header named by the account document at the time it runs' do
    serve_images(avatar_url => [jpeg_bytes.bytesize, [jpeg_bytes]], header_url => [nil, [jpeg_bytes]])

    described_class.perform_now(actor.id)

    expect(requested).to contain_exactly(avatar_url, header_url)
    expect(actor.reload.avatar.blob.metadata['source_url']).to eq(avatar_url)
    expect(actor.header.blob.metadata['source_url']).to eq(header_url)
  end

  it 'does not fetch an image the document no longer names (replaced after the job was queued)' do
    stale_url = 'https://remote.example.com/media/avatar-1.jpg'
    serve_images(avatar_url => [nil, [jpeg_bytes]], header_url => [nil, [jpeg_bytes]],
                 stale_url => [nil, [jpeg_bytes]])
    current_document = actor.raw_data
    actor.update!(raw_data: JSON.parse(current_document).merge('icon' => { 'type' => 'Image', 'url' => stale_url }).to_json)
    described_class.perform_later(actor.id)
    actor.update!(raw_data: current_document)

    perform_enqueued_jobs

    expect(requested).not_to include(stale_url)
    expect(actor.reload.avatar.blob.metadata['source_url']).to eq(avatar_url)
  end

  it 'follows a redirect to the image' do
    moved_url = 'https://remote.example.com/files/avatar-2.jpg'
    serve_images(avatar_url => '/files/avatar-2.jpg', moved_url => [nil, [jpeg_bytes]], header_url => [nil, [jpeg_bytes]])

    described_class.perform_now(actor.id)

    expect(requested).to include(avatar_url, moved_url)
    expect(actor.reload.avatar.blob.metadata['source_url']).to eq(avatar_url)
  end

  it 'does not read an image whose Content-Length is over the limit (16MB)' do
    serve_images(avatar_url => [16.megabytes + 1, [jpeg_bytes]], header_url => [nil, [jpeg_bytes]])

    described_class.perform_now(actor.id)

    expect(actor.reload.avatar).not_to be_attached
    expect(actor.header).to be_attached
  end

  it 'stops reading an image once the bytes read go over the limit' do
    stub_const('ActorCreationService::MAX_IMAGE_SIZE', jpeg_bytes.bytesize)
    serve_images(avatar_url => [nil, [jpeg_bytes, 'x']], header_url => [nil, [jpeg_bytes]])

    described_class.perform_now(actor.id)

    expect(actor.reload.avatar).not_to be_attached
    expect(actor.header).to be_attached
  end

  it 'attaches an image only once when the same update arrives twice' do
    serve_images(avatar_url => [nil, [jpeg_bytes]], header_url => [nil, [jpeg_bytes]])

    2.times { described_class.perform_now(actor.id) }

    expect(requested).to contain_exactly(avatar_url, header_url)
  end

  it 'runs one job at a time for the same account' do
    same_account = Array.new(2) { described_class.new(actor.id).concurrency_key }
    other_account = described_class.new(actor.id + 1).concurrency_key

    expect(same_account.uniq.size).to eq(1)
    expect(same_account.first).not_to eq(other_account)
  end

  it 'is queued instead of downloading when an account is registered from its document' do
    allow(Net::HTTP).to receive(:start)
    data = { 'id' => 'https://remote.example.com/users/carol', 'type' => 'Person', 'preferredUsername' => 'carol',
             'inbox' => 'https://remote.example.com/users/carol/inbox',
             'publicKey' => { 'publicKeyPem' => OpenSSL::PKey::RSA.new(2048).public_key.to_pem },
             'icon' => { 'type' => 'Image', 'url' => avatar_url } }

    registered = nil
    expect { registered = ActorCreationService.create_from_activitypub_data(data) }
      .to have_enqueued_job(described_class).with(kind_of(Integer))
    expect(registered).to be_persisted
    expect(Net::HTTP).not_to have_received(:start)
  end
end
