# frozen_string_literal: true

require 'rails_helper'

# 取り込んでいない相手のアバター。表示の処理は元のURLへ問い合わせず、最後に確かめた結果だけを見る。
# 確かめるのはジョブ(PrefetchRemoteAvatarJob → check_remote_avatar)
RSpec.describe ActorImageProcessor do
  include ActiveJob::TestHelper
  include ActiveSupport::Testing::TimeHelpers

  let(:remote_url) { 'https://media.remote.example/avatars/a.png' }
  let(:actor) { create(:actor, :remote, domain: 'remote.example') }
  let(:processor) { described_class.new(actor) }
  let(:store) { ActiveSupport::Cache::MemoryStore.new }

  before do
    allow(Rails).to receive(:cache).and_return(store)
    allow(actor).to receive(:extract_remote_image_url).with('icon').and_return(remote_url)
    allow(OutboundHttp).to receive(:request).and_raise('表示の処理が相手のサーバへ問い合わせた')
  end

  def answer_head_with(code)
    allow(processor).to receive(:validate_url_for_ssrf!).and_return(true)
    allow(OutboundHttp).to receive(:request).and_return(instance_double(OutboundHttp::Response, code: code))
  end

  describe '#avatar_url' do
    it 'returns the remote URL without asking the remote server, and schedules a check' do
      url = nil

      expect { url = processor.avatar_url }.to have_enqueued_job(PrefetchRemoteAvatarJob).with(actor.id).at_priority(10)

      expect(url).to eq(remote_url)
      expect(OutboundHttp).not_to have_received(:request)
    end

    it 'schedules the check only once in a while' do
      processor.avatar_url

      expect { processor.avatar_url }.not_to have_enqueued_job(PrefetchRemoteAvatarJob)
    end

    it 'returns the fallback icon when the last check found the avatar unreachable' do
      answer_head_with(404)
      processor.check_remote_avatar

      url = nil
      expect { url = processor.avatar_url }.not_to have_enqueued_job(PrefetchRemoteAvatarJob)
      expect(url).to end_with('/icon.png')
    end

    it 'keeps following an old result while it schedules a new check' do
      answer_head_with(404)
      processor.check_remote_avatar

      travel_to((described_class::INACCESSIBLE_FRESH_FOR + 1.minute).from_now) do
        url = nil
        expect { url = processor.avatar_url }.to have_enqueued_job(PrefetchRemoteAvatarJob).with(actor.id)
        expect(url).to end_with('/icon.png')
      end
    end

    it 'treats a result stored as a plain boolean as fresh' do
      store.write("avatar_accessibility:#{Digest::SHA256.hexdigest(remote_url)}", false)

      url = nil
      expect { url = processor.avatar_url }.not_to have_enqueued_job(PrefetchRemoteAvatarJob)
      expect(url).to end_with('/icon.png')
    end
  end

  describe '#check_remote_avatar' do
    it 'remembers a reachable avatar and does not ask again while the result is fresh' do
      answer_head_with(200)

      expect(processor.check_remote_avatar).to be(true)
      expect(processor.check_remote_avatar).to be(true)

      expect(OutboundHttp).to have_received(:request).once
      expect(processor.avatar_url).to eq(remote_url)
    end

    it 'asks again once the result is old' do
      answer_head_with(200)
      processor.check_remote_avatar

      travel_to((described_class::ACCESSIBLE_FRESH_FOR + 1.minute).from_now) { processor.check_remote_avatar }

      expect(OutboundHttp).to have_received(:request).twice
    end

    it 'schedules a refresh of the actor when the avatar is unreachable' do
      answer_head_with(404)

      expect { processor.check_remote_avatar }.to have_enqueued_job(RefreshRemoteActorJob).with(actor.id)
    end

    it 'does not schedule a refresh when the avatar is reachable' do
      answer_head_with(200)

      expect { processor.check_remote_avatar }.not_to have_enqueued_job(RefreshRemoteActorJob)
    end

    it 'schedules the refresh only once within the cooldown window' do
      answer_head_with(404)
      processor.check_remote_avatar

      expect { processor.check_remote_avatar }.not_to have_enqueued_job(RefreshRemoteActorJob)
    end

    it 'does not schedule a refresh for a local actor' do
      local = create(:actor, local: true)
      allow(local).to receive(:extract_remote_image_url).with('icon').and_return(remote_url)
      local_processor = described_class.new(local)
      allow(local_processor).to receive(:validate_url_for_ssrf!).and_return(true)
      allow(OutboundHttp).to receive(:request).and_return(instance_double(OutboundHttp::Response, code: 404))

      expect { local_processor.check_remote_avatar }.not_to have_enqueued_job(RefreshRemoteActorJob)
    end

    it 'does nothing for an actor without an icon' do
      allow(actor).to receive(:extract_remote_image_url).with('icon').and_return(nil)

      expect(processor.check_remote_avatar).to be_nil
      expect(OutboundHttp).not_to have_received(:request)
    end
  end
end
