# frozen_string_literal: true

require 'rails_helper'

# アバターを表示するときは相手のサーバへ確認しに行かず、確認はジョブ(PrefetchRemoteAvatarJob)で行う
RSpec.describe ActorImageProcessor do
  include ActiveJob::TestHelper

  let(:remote_url) { 'https://remote.example.com/a.png' }
  let(:actor) { create(:actor, :remote) }
  let(:processor) { described_class.new(actor) }
  let(:cache) { ActiveSupport::Cache::MemoryStore.new }
  let(:accessibility_key) { "avatar_accessibility:#{Digest::SHA256.hexdigest(remote_url)}" }

  before do
    allow(Rails).to receive(:cache).and_return(cache)
    allow(actor).to receive(:extract_remote_image_url).with('icon').and_return(remote_url)
    allow(OutboundHttp).to receive(:request).and_raise('no request expected')
    allow(processor).to receive(:remote_image_accessible?).and_return(false)
  end

  describe '#avatar_url' do
    it 'returns the remote URL without queueing anything when the URL is known to be reachable' do
      cache.write(accessibility_key, true)

      expect { expect(processor.avatar_url).to eq(remote_url) }.not_to have_enqueued_job
    end

    it 'keeps the fallback icon while an unreachable URL is checked again' do
      processor.check_remote_avatar
      cache.delete(accessibility_key)

      url = nil
      expect { url = processor.avatar_url }.to have_enqueued_job(PrefetchRemoteAvatarJob).with(actor.id)
      expect(url).to end_with('/icon.png')
    end

    it 'returns the remote URL again once the check reaches it' do
      processor.check_remote_avatar
      cache.delete(accessibility_key)
      allow(processor).to receive(:remote_image_accessible?).and_return(true)
      processor.check_remote_avatar
      cache.delete(accessibility_key)

      expect(processor.avatar_url).to eq(remote_url)
    end

    it 'does not queue a check for local actors' do
      local = create(:actor, local: true)
      allow(local).to receive(:extract_remote_image_url).with('icon').and_return(remote_url)

      expect { described_class.new(local).avatar_url }.not_to have_enqueued_job
    end
  end

  describe '#check_remote_avatar' do
    it 'enqueues the refresh only once within the cooldown window' do
      processor.check_remote_avatar
      cache.delete(accessibility_key)

      expect { processor.check_remote_avatar }.not_to have_enqueued_job(RefreshRemoteActorJob)
    end
  end

  describe '#enqueue_avatar_prefetch' do
    it 'does not queue a check while the result of the last check is remembered' do
      cache.write(accessibility_key, true)

      expect { processor.enqueue_avatar_prefetch }.not_to have_enqueued_job(PrefetchRemoteAvatarJob)
    end
  end
end
