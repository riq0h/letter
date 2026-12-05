# frozen_string_literal: true

require 'rails_helper'

# 設定画面(/config/custom_emojis)の絵文字の追加・発見・検索
RSpec.describe 'Custom emojis on the config page', type: :request do
  let(:user) { create(:actor, password: 'correct-horse-battery') }
  let(:image) { fixture_file_upload(Rails.root.join('spec/fixtures/files/test_image.png'), 'image/png') }

  before { post '/login', params: { username: user.username, password: 'correct-horse-battery' } }

  def create_local_emoji(shortcode)
    emoji = build(:custom_emoji, shortcode: shortcode)
    emoji.image.attach(io: StringIO.new('dummy'), filename: "#{shortcode}.png", content_type: 'image/png')
    emoji.tap(&:save!)
  end

  it 'adds a new emoji with its image and category' do
    expect do
      post '/config/custom_emojis', params: { custom_emoji: { shortcode: 'blob_wave', category_id: 'blobs', image: image } }
    end.to change(CustomEmoji.local, :count).by(1)

    expect(response).to redirect_to('/config/custom_emojis')
    emoji = CustomEmoji.local.find_by(shortcode: 'blob_wave')
    expect(emoji.image).to be_attached
    expect(emoji.category_id).to eq('blobs')
  end

  it 'asks for an image when none is given' do
    post '/config/custom_emojis', params: { custom_emoji: { shortcode: 'no_image' } }

    expect(response).to have_http_status(:unprocessable_content)
    expect(CustomEmoji.exists?(shortcode: 'no_image')).to be(false)
  end

  it 'does not leave the uploaded image behind when the emoji cannot be saved' do
    create_local_emoji('taken')

    expect do
      post '/config/custom_emojis', params: { custom_emoji: { shortcode: 'taken', image: image } }
    end.not_to change(ActiveStorage::Blob, :count)

    expect(response).to have_http_status(:unprocessable_content)
  end

  it 'puts the form for discovering emojis of a server outside the search form' do
    get '/config/custom_emojis', params: { tab: 'remote' }

    form = Nokogiri::HTML5(response.body).at_css("form[action='/config/custom_emojis/discover_remote']")
    expect(form.at_css('input[name=domain]')).to be_present
    expect(form.ancestors('form')).to be_empty
  end

  it 'finds an emoji with an underscore in its name, and not one that only matches it as a wildcard' do
    create_local_emoji('blob_cat')
    create_local_emoji('blobxcat')

    get '/config/custom_emojis', params: { tab: 'local', q: 'blob_cat' }

    listed = Nokogiri::HTML5(response.body).css('span.font-mono').map(&:text)
    expect(listed).to eq([':blob_cat:'])
  end
end
