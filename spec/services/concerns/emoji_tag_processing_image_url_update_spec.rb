# frozen_string_literal: true

require 'rails_helper'

# 届いた絵文字の画像のURLは、保存してあるURLと違うときだけ更新する
RSpec.describe EmojiTagProcessing do
  include ActiveJob::TestHelper
  include ActiveSupport::Testing::TimeHelpers

  let(:processor) { Class.new { include EmojiTagProcessing }.new }
  let(:cache) { ActiveSupport::Cache::MemoryStore.new }
  let(:stored_url) { 'https://remote.example/emoji/blobcat.png' }
  let!(:emoji) { create(:custom_emoji, :remote, shortcode: 'blobcat', domain: 'remote.example', image_url: stored_url) }

  before { allow(Rails).to receive(:cache).and_return(cache) }

  def receive_tag(url)
    tag = { 'type' => 'Emoji', 'name' => ':blobcat:', 'icon' => { 'type' => 'Image', 'url' => url } }
    processor.send(:process_emoji_tags, [tag], domain: 'remote.example')
  end

  def cache_image
    emoji.image.attach(io: StringIO.new('img'), filename: 'blobcat.png', content_type: 'image/png')
  end

  # 絵文字の表(custom_emojis)への問い合わせの回数(スキーマの読み込みは数えない)
  def emoji_queries(&)
    count = 0
    counter = lambda do |_name, _start, _finish, _id, payload|
      count += 1 if payload[:name] != 'SCHEMA' && payload[:sql].include?('"custom_emojis"')
    end
    ActiveSupport::Notifications.subscribed(counter, 'sql.active_record', &)
    count
  end

  it 'only looks the emoji up when an emoji whose image is already cached arrives with the same URL' do
    cache_image
    updated_at = emoji.reload.updated_at

    allow(cache).to receive(:delete).and_call_original
    queries = nil
    expect { queries = emoji_queries { receive_tag(stored_url) } }.not_to have_enqueued_job

    expect(queries).to eq(1)
    expect(cache).not_to have_received(:delete)
    expect(emoji.reload.updated_at).to eq(updated_at)
    expect(emoji.image).to be_attached
  end

  it 'drops the cached image and caches the new one when the URL has changed' do
    cache_image
    cache.write("emoji_img_cache:#{emoji.id}", true)

    expect { receive_tag('https://remote.example/emoji/blobcat-v2.png') }
      .to have_enqueued_job(CacheRemoteEmojiJob).with(emoji.id)

    emoji.reload
    expect(emoji[:image_url]).to eq('https://remote.example/emoji/blobcat-v2.png')
    expect(emoji.image).not_to be_attached
    expect(emoji.url).to eq('https://remote.example/emoji/blobcat-v2.png')
  end

  it 'lets the job for the new URL cache the image, not taking the old one as cached' do
    cache_image
    service = RemoteEmojiCopyService.new
    allow(RemoteEmojiCopyService).to receive(:new).and_return(service)
    allow(service).to receive(:download_image).with('https://remote.example/emoji/blobcat-v2.png').and_return('new image')

    receive_tag('https://remote.example/emoji/blobcat-v2.png')
    perform_enqueued_jobs(only: CacheRemoteEmojiJob)

    expect(emoji.reload.image.download).to eq('new image')
  end

  it 'does not attach an image downloaded from a URL that was replaced during the download' do
    service = RemoteEmojiCopyService.new
    allow(service).to receive(:download_image) do
      receive_tag('https://remote.example/emoji/blobcat-v2.png')
      'old image'
    end

    expect(service.cache_in_place(CustomEmoji.find(emoji.id))[:success]).to be(false)
    expect(emoji.reload.image).not_to be_attached
  end

  it 'leaves an emoji of this server alone' do
    local = build(:custom_emoji, domain: nil, shortcode: 'localcat')
    local.image.attach(io: StringIO.new('img'), filename: 'localcat.png', content_type: 'image/png')
    local.save!

    local.update_remote_image_url!('https://remote.example/emoji/blobcat-v2.png')

    expect(local.reload.image).to be_attached
    expect(local[:image_url]).to be_nil
  end

  it 'does not clear the list of this server\'s emojis for an emoji of another server' do
    cache.write(CustomEmoji::API_CACHE_KEY, 'cached list')

    receive_tag('https://remote.example/emoji/blobcat-v2.png')

    expect(cache.read(CustomEmoji::API_CACHE_KEY)).to eq('cached list')
  end

  describe RemoteEmojiDiscoveryService do
    it 'only looks the emoji up when a cached emoji is found again with the same URL' do
      cache_image
      object = { 'tag' => [{ 'type' => 'Emoji', 'name' => ':blobcat:', 'icon' => { 'url' => stored_url } }] }

      expect(emoji_queries { described_class.new.extract_from_activitypub_object(object, 'remote.example') }).to eq(1)
      expect(emoji.reload.image).to be_attached
    end
  end

  describe CacheRemoteEmojiJob do
    let(:service) { instance_double(RemoteEmojiCopyService) }

    before { allow(RemoteEmojiCopyService).to receive(:new).and_return(service) }

    it 'waits longer before the next try when the image is gone' do
      allow(service).to receive(:cache_in_place).and_return({ success: false, error: 'Failed to download image: HTTP 404' })
      described_class.perform_now(emoji.id)

      travel(13.hours) do
        expect { CustomEmoji.find(emoji.id).request_remote_image_cache }.not_to have_enqueued_job(described_class)
      end
      travel(49.hours) do
        expect { CustomEmoji.find(emoji.id).request_remote_image_cache }.to have_enqueued_job(described_class)
      end
    end

    it 'caches the image at once when a new URL arrives after the old image was gone' do
      allow(service).to receive(:cache_in_place).and_return({ success: false, error: 'Failed to download image: HTTP 410' })
      described_class.perform_now(emoji.id)

      expect { receive_tag('https://remote.example/emoji/blobcat-v2.png') }
        .to have_enqueued_job(described_class).with(emoji.id)
    end
  end
end
