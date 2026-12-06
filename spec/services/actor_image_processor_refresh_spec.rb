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
    it 'returns the remote URL without a request and leaves the check to a job when nothing is known yet' do
      url = nil
      expect { url = processor.avatar_url }.to have_enqueued_job(PrefetchRemoteAvatarJob).with(actor.id).at_priority(10)

      expect(url).to eq(remote_url)
      expect(processor).not_to have_received(:remote_image_accessible?)
    end

    it 'queues the check only once while it is pending' do
      processor.avatar_url

      expect { processor.avatar_url }.not_to have_enqueued_job(PrefetchRemoteAvatarJob)
    end

    it 'returns the remote URL without queueing anything when the URL is known to be reachable' do
      cache.write(accessibility_key, true)

      expect { expect(processor.avatar_url).to eq(remote_url) }.not_to have_enqueued_job
    end

    it 'returns the fallback icon without a request when the URL is known to be unreachable' do
      cache.write(accessibility_key, false)

      expect { expect(processor.avatar_url).to end_with('/icon.png') }.not_to have_enqueued_job
      expect(processor).not_to have_received(:remote_image_accessible?)
    end

    it 'keeps the fallback icon while an unreachable URL is checked again' do
      processor.check_remote_avatar
      cache.delete(accessibility_key)
      cache.delete("avatar_prefetch:#{actor.id}")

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
    it 'remembers an unreachable URL and enqueues a refresh of the actor' do
      expect { processor.check_remote_avatar }.to have_enqueued_job(RefreshRemoteActorJob).with(actor.id)

      expect(cache.read(accessibility_key)).to be(false)
      expect(processor.avatar_url).to end_with('/icon.png')
    end

    it 'enqueues the refresh only once within the cooldown window' do
      processor.check_remote_avatar
      cache.delete(accessibility_key)

      expect { processor.check_remote_avatar }.not_to have_enqueued_job(RefreshRemoteActorJob)
    end

    it 'remembers a reachable URL without a refresh' do
      allow(processor).to receive(:remote_image_accessible?).and_return(true)

      expect { processor.check_remote_avatar }.not_to have_enqueued_job(RefreshRemoteActorJob)
      expect(cache.read(accessibility_key)).to be(true)
    end
  end

  describe '#enqueue_avatar_prefetch' do
    it 'does not queue a check while the result of the last check is remembered' do
      cache.write(accessibility_key, true)

      expect { processor.enqueue_avatar_prefetch }.not_to have_enqueued_job(PrefetchRemoteAvatarJob)
    end
  end
end
