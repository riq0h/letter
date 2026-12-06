# frozen_string_literal: true

require 'rails_helper'
# 保存先のクラスは、最初に保存先を使うときに読み込まれる。どの例が先に走っても差し替えられるよう、先に読んでおく
require 'active_storage/service/disk_service'

# アップロードの失敗の応答。ファイルが無いとき・受け付けられないファイルや読めない画像のときは理由を返し(422)、
# 保存先の障害などのこちら側の失敗では、例外の文(内部のパスなど)を返さずに500にする
# (Mastodonの Api::V2::MediaController と同じく、読めないファイルは422、処理の失敗は500)
RSpec.describe 'Media upload failures', type: :request do
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback', confidential: false)
  end
  let(:token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: owner.id, application: application, scopes: 'read write',
                                    expires_in: 2.hours)
  end
  let(:headers) { { 'Authorization' => "Bearer #{token.token}" } }
  let(:image) { fixture_file_upload(Rails.root.join('spec/fixtures/files/test_image.png'), 'image/png') }
  let(:upload_paths) { %w[/api/v1/media /api/v2/media] }

  it 'says that the file is missing when an upload has no file, or a value that is not a file' do
    [{ description: 'A cat' }, { file: 'not a file', description: 'A cat' }].each do |params|
      upload_paths.each do |path|
        post path, params: params, headers: headers

        expect(response).to have_http_status(:unprocessable_content)
        expect(response.parsed_body['error']).to eq('File parameter is required')
      end
    end
  end

  it 'does not expose the error of the storage when the file cannot be stored' do
    allow_any_instance_of(ActiveStorage::Service::DiskService).to receive(:upload)
      .and_raise(Errno::ENOSPC, '/srv/storage/secret/path')

    upload_paths.each do |path|
      post path, params: { file: image }, headers: headers

      expect(response).to have_http_status(:internal_server_error)
      expect(response.parsed_body['error']).to eq('Error processing uploaded media')
      expect(response.body).not_to include('secret')
    end
  end

  it 'tells the reason when the file type is not accepted' do
    text = Rack::Test::UploadedFile.new(StringIO.new('just text'), 'text/plain', original_filename: 'note.txt')

    post '/api/v2/media', params: { file: text }, headers: headers

    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body['error']).to start_with('File type not allowed')
  end

  it 'tells that the image could not be read when the file is broken' do
    upload_paths.each do |path|
      broken = Rack::Test::UploadedFile.new(StringIO.new("\x89PNG\r\n\x1A\nbroken".b), 'image/png', original_filename: 'broken.png')

      post path, params: { file: broken }, headers: headers

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body['error']).to eq('Failed to process image')
    end
    expect(MediaAttachment.count).to eq(0)
  end
end
