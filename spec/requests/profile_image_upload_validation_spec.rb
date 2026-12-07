# frozen_string_literal: true

require 'rails_helper'

# プロフィールの編集で送られたアバター・ヘッダーが受け付けられなければ422を返し、何も変えない。
# ほかの項目が保存できなければ、画像も付けない(Mastodonと同じ)
RSpec.describe 'PATCH /api/v1/accounts/update_credentials with images', type: :request do
  let(:user) { create(:actor, username: 'owner', local: true, display_name: 'Owner') }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback', confidential: false)
  end
  let(:token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application, scopes: 'read write',
                                    expires_in: 2.hours)
  end
  let(:auth) { { 'Authorization' => "Bearer #{token.token}" } }
  let(:png) { Rack::Test::UploadedFile.new(Rails.root.join('spec/fixtures/files/test_image.png'), 'image/png') }

  def text_file
    file = Tempfile.new(['notes', '.png'])
    file.write('this is not an image')
    file.rewind
    Rack::Test::UploadedFile.new(file.path, 'image/png')
  end

  it 'refuses a file that is not an image and keeps the other fields' do
    patch '/api/v1/accounts/update_credentials', params: { display_name: 'New name', avatar: text_file }, headers: auth

    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body['error']).to start_with('Validation failed: Avatar')
    expect(user.reload.display_name).to eq('Owner')
  end

  it 'refuses an image that cannot be read and keeps the other fields' do
    file = Tempfile.new(['photo', '.jpg'], binmode: true)
    file.write("\xFF\xD8\xFF\xE0\x00\x10JFIF\x00 cut off here".b)
    file.rewind

    patch '/api/v1/accounts/update_credentials',
          params: { display_name: 'New name', header: Rack::Test::UploadedFile.new(file.path, 'image/jpeg') }, headers: auth

    expect(response).to have_http_status(:unprocessable_content)
    expect(user.reload.display_name).to eq('Owner')
    expect(user.header).not_to be_attached
  end

  it 'refuses an image over the size limit' do
    stub_const('FileUploadHandler::PROFILE_IMAGE_SIZE_LIMITS', { avatar: 1.kilobyte, header: 1.kilobyte })

    patch '/api/v1/accounts/update_credentials', params: { header: png }, headers: auth

    expect(response).to have_http_status(:unprocessable_content)
    expect(user.reload.header).not_to be_attached
  end

  it 'does not attach the image when the other fields cannot be saved' do
    patch '/api/v1/accounts/update_credentials', params: { display_name: 'x' * 501, header: png }, headers: auth

    expect(response).to have_http_status(:unprocessable_content)
    expect(user.reload.header).not_to be_attached
  end

  it 'attaches a valid image together with the fields' do
    patch '/api/v1/accounts/update_credentials', params: { display_name: 'New name', header: png }, headers: auth

    expect(response).to have_http_status(:ok)
    expect(user.reload.display_name).to eq('New name')
    expect(user.header).to be_attached
  end

  it 'accepts the fields as a JSON array' do
    patch '/api/v1/accounts/update_credentials',
          params: { fields_attributes: [{ name: 'Site', value: 'https://tea.example' }, { name: 'Tea', value: 'green' }] }.to_json,
          headers: auth.merge('Content-Type' => 'application/json')

    expect(response).to have_http_status(:ok)
    expect(JSON.parse(user.reload.fields)).to eq([{ 'name' => 'Site', 'value' => 'https://tea.example' },
                                                  { 'name' => 'Tea', 'value' => 'green' }])
  end
end
