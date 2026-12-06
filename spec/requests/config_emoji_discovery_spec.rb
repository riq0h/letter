# frozen_string_literal: true

require 'rails_helper'

# 設定画面からの、他サーバの絵文字の発見
RSpec.describe 'Emoji discovery on the config page', type: :request do
  include ActiveJob::TestHelper

  let(:user) { create(:actor, password: 'correct-horse-battery') }

  before { post '/login', params: { username: user.username, password: 'correct-horse-battery' } }

  it 'starts a sweep over all servers when no domain is given' do
    post '/config/custom_emojis/discover_remote'

    expect(RemoteEmojiDiscoveryJob).to have_been_enqueued.with(no_args).once
    expect(flash[:notice]).to be_present
  end

  it 'does not start a second sweep while one is running' do
    allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
    post '/config/custom_emojis/discover_remote'

    post '/config/custom_emojis/discover_remote', headers: { 'Accept-Language' => 'ja' }

    expect(RemoteEmojiDiscoveryJob).to have_been_enqueued.once
    expect(flash[:alert]).to eq('接触済みドメインからの絵文字発見は実行中です')
  end

  it 'starts the discovery for one server when a domain is given' do
    post '/config/custom_emojis/discover_remote', params: { domain: ' remote.example ' }

    expect(RemoteEmojiDiscoveryJob).to have_been_enqueued.with('remote.example')
  end
end
