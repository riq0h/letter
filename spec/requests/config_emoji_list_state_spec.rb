# frozen_string_literal: true

require 'rails_helper'

# 設定画面の絵文字の一覧: 有効・無効の絞り込み、操作の後に戻る一覧、まとめての操作の後のAPIの一覧、確認の表示
RSpec.describe 'Emoji list on the config page', type: :request do
  let(:user) { create(:actor, password: 'correct-horse-battery') }

  before { post '/login', params: { username: user.username, password: 'correct-horse-battery' } }

  def local_emoji(shortcode, disabled: false)
    emoji = build(:custom_emoji, shortcode: shortcode, disabled: disabled)
    emoji.image.attach(io: StringIO.new('dummy'), filename: "#{shortcode}.png", content_type: 'image/png')
    emoji.tap(&:save!)
  end

  def remote_emoji(shortcode, **attributes)
    create(:custom_emoji, :remote, shortcode: shortcode, domain: 'emoji.example',
                                   image_url: "https://emoji.example/#{shortcode}.png", **attributes)
  end

  it 'lists only the disabled emojis when asked to, and keeps the choice in the page links' do
    local_emoji('shown_one')
    51.times { |index| local_emoji("hidden_#{index}", disabled: true) }

    get '/config/custom_emojis', params: { tab: 'local', enabled: 'false' }

    expect(response.body).not_to include(':shown_one:')
    expect(response.body).to include('51件の絵文字')
    expect(response.body).to match(/href="[^"]*enabled=false[^"]*page=2|href="[^"]*page=2[^"]*enabled=false/)
  end

  it 'returns to the same list after disabling one emoji' do
    emoji = remote_emoji('blob_far')

    patch "/config/custom_emojis/#{emoji.id}/disable", params: { tab: 'remote', q: 'blob', page: '2' }

    expect(emoji.reload.disabled).to be(true)
    expect(response).to redirect_to('/config/custom_emojis?page=2&q=blob&tab=remote')
  end

  it 'shows the last remaining page after the only emoji of the last page is deleted' do
    51.times { |index| remote_emoji("blob_#{index}") }
    last = CustomEmoji.remote.order(created_at: :desc, id: :desc).last

    delete "/config/custom_emojis/#{last.id}", params: { tab: 'remote', page: '2' }
    follow_redirect!

    expect(request.fullpath).to include('page=2')
    expect(response.body).to include('50件の絵文字')
    expect(response.body).to include(':blob_')
  end

  it 'drops deleted emojis from the API list right after a bulk deletion' do
    allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
    emoji = local_emoji('going_away')
    get '/api/v1/custom_emojis'
    expect(response.parsed_body.pluck('shortcode')).to include('going_away')

    post '/config/custom_emojis/bulk_action', params: { action_type: 'delete', emoji_ids: [emoji.id], tab: 'local' }
    get '/api/v1/custom_emojis'

    expect(response.parsed_body.pluck('shortcode')).not_to include('going_away')
  end

  it 'asks before copying a remote emoji and before deleting a relay' do
    remote_emoji('blob_copy')
    Relay.create!(inbox_url: 'https://relay.example/inbox', state: 'idle')

    get '/config/custom_emojis', params: { tab: 'remote' }
    copy_form = response.body[/<form[^>]*copy_remote[^>]*>/]
    expect(copy_form).to match(/data-turbo-confirm="[^"]*blob_copy/)

    get '/config/relays'
    expect(response.body).to match(/<form[^>]*data-turbo-confirm=/)
  end
end
