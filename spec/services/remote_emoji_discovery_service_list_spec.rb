# frozen_string_literal: true

require 'rails_helper'

# サーバの絵文字の一覧からの発見
RSpec.describe RemoteEmojiDiscoveryService do
  include ActiveJob::TestHelper

  let(:list) { Array.new(3) { |i| { 'shortcode' => "blob#{i}", 'url' => "https://remote.example/emoji/blob#{i}.png" } } }

  before do
    allow_any_instance_of(described_class).to receive(:resolve_host).and_return([IPAddr.new('93.184.216.34')])
    allow(OutboundHttp).to receive(:get).and_return(OutboundHttp::Response.new(code: 200, body: list.to_json))
  end

  it 'asks only for the emoji list of the server' do
    described_class.new.discover_from_domain('remote.example')

    expect(OutboundHttp).to have_received(:get).once
    expect(OutboundHttp).to have_received(:get).with('https://remote.example/api/v1/custom_emojis', anything)
  end

  it 'records the emojis without fetching their images' do
    expect { described_class.new.discover_from_domain('remote.example') }
      .not_to have_enqueued_job(CacheRemoteEmojiJob)

    expect(CustomEmoji.where(domain: 'remote.example').pluck(:shortcode)).to contain_exactly('blob0', 'blob1', 'blob2')
  end

  it 'returns the number of newly recorded emojis' do
    create(:custom_emoji, :remote, shortcode: 'blob0', domain: 'remote.example', image_url: 'https://remote.example/emoji/blob0.png')

    expect(described_class.new.discover_from_domain('remote.example')).to eq(2)
  end

  it 'does not fetch the image of a known emoji whose URL changed when the image was never stored' do
    known = create(:custom_emoji, :remote, shortcode: 'blob0', domain: 'remote.example',
                                           image_url: 'https://remote.example/emoji/old-blob0.png')
    allow(Rails.cache).to receive(:write).and_return(true)

    expect { described_class.new.discover_from_domain('remote.example') }.not_to have_enqueued_job(CacheRemoteEmojiJob)

    expect(known.reload[:image_url]).to eq('https://remote.example/emoji/blob0.png')
  end

  it 'reads no more entries than the given limit' do
    expect(described_class.new.discover_from_domain('remote.example', limit: 1)).to eq(1)
    expect(CustomEmoji.where(domain: 'remote.example').count).to eq(1)
  end

  it 'still fetches the image of an emoji that arrives with a post' do
    tag = { 'type' => 'Emoji', 'name' => ':blobcat:', 'icon' => { 'url' => 'https://remote.example/emoji/blobcat.png' } }
    allow(Rails.cache).to receive(:write).and_return(true)

    expect { described_class.new.extract_from_activitypub_object({ 'tag' => [tag] }, 'remote.example') }
      .to have_enqueued_job(CacheRemoteEmojiJob)
  end

  it 'records nothing when the list is not an array' do
    allow(OutboundHttp).to receive(:get).and_return(OutboundHttp::Response.new(code: 200, body: '{"error":"nope"}'))

    expect(described_class.new.discover_from_domain('remote.example')).to eq(0)
  end
end
