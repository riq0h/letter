# frozen_string_literal: true

require 'rails_helper'

RSpec.describe PrefetchRemoteAvatarJob do
  include ActiveJob::TestHelper

  let(:avatar_url) { 'https://media.remote.example/avatars/a.png' }
  let(:actor) do
    create(:actor, :remote, raw_data: { 'icon' => { 'type' => 'Image', 'url' => avatar_url } }.to_json)
  end

  before do
    allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
    allow_any_instance_of(ActorImageProcessor).to receive(:validate_url_for_ssrf!).and_return(true)
    # 相手のサーバは、アバターの元のURLに404を返す
    allow(OutboundHttp).to receive(:request).and_return(instance_double(OutboundHttp::Response, code: 404))
  end

  it 'asks the remote server for the avatar and enqueues a refresh of the actor when the URL is stale' do
    expect { described_class.perform_now(actor.id) }.to have_enqueued_job(RefreshRemoteActorJob).with(actor.id)

    expect(OutboundHttp).to have_received(:request).with(:head, avatar_url, any_args)
  end

  it 'does not ask the remote server about an actor whose avatar is already attached' do
    actor.avatar.attach(io: StringIO.new('img'), filename: 'a.png', content_type: 'image/png')

    expect { described_class.perform_now(actor.id) }.not_to have_enqueued_job(RefreshRemoteActorJob)

    expect(OutboundHttp).not_to have_received(:request)
  end

  it 'ignores missing or local actors' do
    expect { described_class.perform_now(-1) }.not_to raise_error
  end
end
