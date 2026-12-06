# frozen_string_literal: true

require 'rails_helper'

# キャッシュに印を置いて、同じ処理を繰り返さないようにしている箇所。印を覚えるキャッシュで確かめる
RSpec.describe 'Cooldowns kept in the cache', :memory_cache do # rubocop:disable RSpec/DescribeClass
  include ActiveJob::TestHelper
  include ActiveSupport::Testing::TimeHelpers

  describe 'fetching the image of a remote emoji when it is displayed' do
    let(:emoji_id) { create(:custom_emoji, :remote, skip_image_prefetch: true).id }

    def display
      CustomEmoji.find(emoji_id).to_activitypub
    end

    it 'asks once, however many times the emoji is displayed' do
      expect { 3.times { display } }.to have_enqueued_job(CacheRemoteEmojiJob).with(emoji_id).once
    end

    it 'asks again after the retry interval' do
      display

      travel_to(CustomEmoji::IMAGE_CACHE_RETRY_INTERVAL.from_now + 1.minute) do
        expect { display }.to have_enqueued_job(CacheRemoteEmojiJob).with(emoji_id).once
      end
    end

    it 'keeps a separate interval for each emoji' do
      other_id = create(:custom_emoji, :remote, skip_image_prefetch: true).id
      display

      expect { CustomEmoji.find(other_id).to_activitypub }.to have_enqueued_job(CacheRemoteEmojiJob).with(other_id)
    end

    it 'waits longer once the image turned out to be gone on its server' do
      display
      CustomEmoji.find(emoji_id).defer_remote_image_cache

      travel_to(CustomEmoji::IMAGE_CACHE_RETRY_INTERVAL.from_now + 1.minute) do
        expect { display }.not_to have_enqueued_job(CacheRemoteEmojiJob)
      end
      travel_to(CustomEmoji::IMAGE_GONE_RETRY_INTERVAL.from_now + 1.minute) do
        expect { display }.to have_enqueued_job(CacheRemoteEmojiJob).with(emoji_id)
      end
    end

    it 'asks right away when a remote emoji is recorded' do
      expect { create(:custom_emoji, :remote) }.to have_enqueued_job(CacheRemoteEmojiJob).once
    end
  end

  describe 'refreshing the accounts whose profile uses an emoji that is gone' do
    let(:emoji) { create(:custom_emoji, :remote, shortcode: 'blobcat', domain: 'origin.example', skip_image_prefetch: true) }
    let!(:owner) { create(:actor, :remote, domain: 'origin.example', display_name: 'Mika :blobcat:') }
    let!(:another_owner) { create(:actor, :remote, domain: 'origin.example', note: 'hello :blobcat:') }

    before do
      service = instance_double(RemoteEmojiCopyService)
      allow(RemoteEmojiCopyService).to receive(:new).and_return(service)
      allow(service).to receive(:cache_in_place).and_return({ success: false, error: 'Failed to download image: HTTP 404' })
    end

    it 'refreshes each account once, not every time the image is tried' do
      expect { 2.times { CacheRemoteEmojiJob.perform_now(emoji.id) } }
        .to have_enqueued_job(RefreshRemoteActorJob).with(owner.id).once
        .and have_enqueued_job(RefreshRemoteActorJob).with(another_owner.id).once
    end

    it 'refreshes them again half a day later' do
      CacheRemoteEmojiJob.perform_now(emoji.id)

      travel_to(13.hours.from_now) do
        expect { CacheRemoteEmojiJob.perform_now(emoji.id) }.to have_enqueued_job(RefreshRemoteActorJob).with(owner.id).once
      end
    end
  end

  describe 'servers that answer only to signed requests' do
    let(:document) { { 'id' => 'https://closed.example/users/kai', 'type' => 'Person' } }
    let(:requests) { [] }

    before do
      create(:actor, local: true)
      allow(Resolv).to receive(:getaddresses).and_return(['93.184.216.34'])
      allow(OutboundHttp).to receive(:get) do |url, headers:, **|
        requests << { url: url, signed: headers.key?('Signature') }
        if url.include?('closed.example') && !headers.key?('Signature')
          OutboundHttp::Response.new(code: 401)
        else
          OutboundHttp::Response.new(code: 200, headers: { 'Content-Type' => 'application/activity+json' },
                                     body: document.merge('id' => url).to_json)
        end
      end
    end

    it 'signs from the first request once the server has asked for a signature' do
      expect(ActivityPubHttpClient.fetch_object('https://closed.example/users/kai')).to include('type' => 'Person')
      expect(requests.pluck(:signed)).to eq([false, true])

      requests.clear
      expect(ActivityPubHttpClient.fetch_object('https://closed.example/users/noa')).to include('type' => 'Person')
      expect(requests.pluck(:signed)).to eq([true])
    end

    it 'keeps asking other servers without a signature' do
      ActivityPubHttpClient.fetch_object('https://closed.example/users/kai')
      requests.clear

      ActivityPubHttpClient.fetch_object('https://open.example/users/rin')

      expect(requests.pluck(:signed)).to eq([false])
    end
  end

  describe 'recording streaming events only while a client is connected' do
    let(:owner) { create(:actor, local: true) }
    let(:author) { create(:actor, :remote) }

    def events_of_a_new_post
      StreamingEvent.delete_all
      status = create(:activity_pub_object, :remote, actor: author)
      StreamingEvent.publish_status_update(status)
      StreamingEvent.pluck(:kind)
    end

    it 'records nothing before any client has connected' do
      expect(events_of_a_new_post).to be_empty
      expect(Streaming::Listeners.listening?(owner.id)).to be(false)
    end

    it 'records events once a connection has been marked, and tells the connected user from the others' do
      Streaming::Listeners.mark(user_ids: [owner.id], timelines: false)

      expect(events_of_a_new_post).to include('status.update')
      expect(Streaming::Listeners.listening?(owner.id)).to be(true)
      expect(Streaming::Listeners.listening?(owner.id + 1)).to be(false)
      expect(Streaming::Listeners.timelines_listening?).to be(false)
    end

    it 'records the events of the public timelines only while a client follows one of them' do
      Streaming::Listeners.mark(user_ids: [owner.id], timelines: false)
      expect(events_of_a_new_post).not_to include('status')

      Streaming::Listeners.mark(user_ids: [owner.id], timelines: true)
      expect(events_of_a_new_post).to include('status')
    end

    it 'stops recording when the mark has not been renewed for a while' do
      Streaming::Listeners.mark(user_ids: [owner.id], timelines: true)

      travel_to(Streaming::Listeners::TTL.from_now + 1.second) do
        expect(events_of_a_new_post).to be_empty
        expect(Streaming::Listeners.timelines_listening?).to be(false)
      end
    end
  end

  describe 'instance settings' do
    it 'returns a changed setting at once' do
      InstanceConfig.set('instance_name', 'First name')
      expect(InstanceConfig.get('instance_name')).to eq('First name')

      InstanceConfig.set('instance_name', 'Second name')

      expect(InstanceConfig.get('instance_name')).to eq('Second name')
    end
  end
end
