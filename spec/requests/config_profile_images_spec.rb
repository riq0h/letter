# frozen_string_literal: true

require 'rails_helper'

# 設定画面(/config)でのアバター・ヘッダーの説明(代替テキスト)の入力と、画像の削除
RSpec.describe 'Profile images on the config page', type: :request do
  include ActiveJob::TestHelper

  let(:user) { create(:actor, password: 'correct-horse-battery') }
  let(:image_path) { Rails.root.join('spec/fixtures/files/test_image.png') }
  let(:png) { Rack::Test::UploadedFile.new(image_path, 'image/png') }

  before do
    user.attach_avatar_with_folder(io: image_path.open('rb'), filename: 'face.png', content_type: 'image/png')
    ActorImageProcessor.new(user).attach_header_with_folder(io: image_path.open('rb'), filename: 'sky.png',
                                                            content_type: 'image/png')
    user.update_columns(avatar_description: 'A cup of tea', header_description: 'A tea field')
    post '/login', params: { username: user.username, password: 'correct-horse-battery' }
  end

  def submit(actor)
    patch '/config', params: { config: { instance_name: 'letter' }, actor: { display_name: user.display_name }.merge(actor) }
  end

  it 'shows the descriptions in the form, with a choice to remove each image' do
    get '/config'

    page = response.parsed_body
    expect(page.at_css('textarea[name="actor[avatar_description]"]').text.strip).to eq('A cup of tea')
    expect(page.at_css('textarea[name="actor[header_description]"]').text.strip).to eq('A tea field')
    expect(page.at_css('textarea[name="actor[avatar_description]"]')['maxlength']).to eq('300')
    expect(page.at_css('input[type="checkbox"][name="actor[remove_avatar]"]')).to be_present
    expect(page.at_css('input[type="checkbox"][name="actor[remove_header]"]')).to be_present
  end

  it 'does not offer to remove an image that is not set' do
    user.header.purge

    get '/config'

    page = response.parsed_body
    expect(page.at_css('input[name="actor[remove_avatar]"]')).to be_present
    expect(page.at_css('input[name="actor[remove_header]"]')).to be_nil
  end

  it 'saves the descriptions and sends an Update', :memory_cache do
    expect { submit(avatar_description: 'A pot of tea', header_description: '') }
      .to have_enqueued_job(SendProfileUpdateJob).with(user.id)

    expect(response).to redirect_to('/config')
    expect(user.reload).to have_attributes(avatar_description: 'A pot of tea', header_description: '')
    expect(user.to_activitypub['icon']).to include('summary' => 'A pot of tea')
    expect(user.to_activitypub['image']).not_to have_key('summary')
  end

  # 説明を消すことと画像を外すことは、1回のUpdateにまとめて送る
  it 'removes an image together with its description, and sends one Update', :memory_cache do
    expect { submit(remove_header: '1', avatar_description: 'A cup of tea', header_description: 'A tea field') }
      .to have_enqueued_job(SendProfileUpdateJob).with(user.id).exactly(:once)

    expect(response).to redirect_to('/config')
    expect(user.reload.header).not_to be_attached
    expect(user.avatar).to be_attached
    expect(user).to have_attributes(avatar_description: 'A cup of tea', header_description: '')
    expect(user.to_activitypub).not_to have_key('image')
  end

  it 'keeps a new image that is chosen together with the removal' do
    old_blob = user.avatar.blob

    submit(remove_avatar: '1', avatar: png, avatar_description: 'A new cup')

    expect(response).to redirect_to('/config')
    expect(user.reload.avatar).to be_attached
    expect(user.avatar.blob).not_to eq(old_blob)
    expect(user.avatar_description).to eq('A new cup')
  end

  # 入力欄は改行を CRLF で送る。改行を含む説明は、ほかの項目を保存しても変わらない
  it 'keeps a description with line breaks when the form is saved again' do
    user.update_columns(avatar_description: "A cup\nof tea")

    get '/config'
    expect(response.parsed_body.at_css('textarea[name="actor[avatar_description]"]').text).to include("A cup\nof tea")

    expect { submit(avatar_description: "A cup\r\nof tea", header_description: 'A tea field') }
      .not_to(change { user.reload.updated_at })
    expect(user.avatar_description).to eq("A cup\nof tea")

    full = "#{'a' * 149}\r\n#{'b' * 150}"
    submit(avatar_description: full, header_description: 'A tea field')
    expect(response).to redirect_to('/config')
    expect(user.reload.avatar_description).to eq("#{'a' * 149}\n#{'b' * 150}")
  end

  it 'refuses a description over the limit and keeps the images' do
    submit(remove_header: '1', avatar_description: 'a' * 301)

    expect(response).to have_http_status(:unprocessable_content)
    expect(user.reload.header).to be_attached
    expect(user).to have_attributes(avatar_description: 'A cup of tea', header_description: 'A tea field')
  end
end
