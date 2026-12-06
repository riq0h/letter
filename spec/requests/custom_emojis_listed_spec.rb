# frozen_string_literal: true

require 'rails_helper'

# GET /api/v1/custom_emojis は、このサーバの有効な絵文字のうち、ピッカーに出すものだけを返す(Mastodonの CustomEmoji.listed)
RSpec.describe 'GET /api/v1/custom_emojis', type: :request do
  let(:cache) { ActiveSupport::Cache::MemoryStore.new }

  before { allow(Rails).to receive(:cache).and_return(cache) }

  def create_local_emoji(shortcode, **attrs)
    emoji = build(:custom_emoji, :local, shortcode: shortcode, **attrs)
    emoji.image.attach(io: StringIO.new('dummy'), filename: "#{shortcode}.png", content_type: 'image/png')
    emoji.tap(&:save!)
  end

  def shortcodes
    response.parsed_body.pluck('shortcode')
  end

  it 'leaves out emojis hidden from the picker' do
    create_local_emoji('blobtea')
    create_local_emoji('blobsecret', visible_in_picker: false)
    create(:custom_emoji, :remote, shortcode: 'remotetea')

    get '/api/v1/custom_emojis'

    expect(shortcodes).to eq(['blobtea'])
  end

  it 'keeps the cached list when an emoji of another server is stored, and refreshes it for a local emoji' do
    create_local_emoji('blobtea')
    get '/api/v1/custom_emojis'

    create(:custom_emoji, :remote, shortcode: 'remotetea')
    expect(cache.exist?(CustomEmoji::API_CACHE_KEY)).to be(true)

    create_local_emoji('blobcoffee')
    expect(cache.exist?(CustomEmoji::API_CACHE_KEY)).to be(false)

    get '/api/v1/custom_emojis'
    expect(shortcodes).to eq(%w[blobcoffee blobtea])
  end
end
