# frozen_string_literal: true

require 'rails_helper'

# Active Storageはファイルの配信だけを通し、アップロードの入口は開けない
RSpec.describe 'Active Storage routes' do # rubocop:disable RSpec/DescribeClass
  let(:blob_params) do
    { blob: { filename: 'page.html', byte_size: 5, checksum: 'XUFAKrxLKna5cZ2REBfFkg==', content_type: 'text/html' } }
  end

  it 'does not accept direct uploads' do
    expect do
      post '/rails/active_storage/direct_uploads', params: blob_params, as: :json
    end.not_to change(ActiveStorage::Blob, :count)

    expect(response).to have_http_status(:not_found)
  end

  it 'does not accept writes to the disk service, even with a valid upload URL' do
    blob = ActiveStorage::Blob.create_before_direct_upload!(filename: 'page.html', byte_size: 5,
                                                            checksum: 'XUFAKrxLKna5cZ2REBfFkg==',
                                                            content_type: 'text/html')
    url = ActiveStorage::Current.set(url_options: { host: 'www.example.com' }) { blob.service_url_for_direct_upload }

    put URI(url).path, params: 'hello', headers: { 'Content-Type' => 'text/html' }

    expect(response).to have_http_status(:not_found)
    expect(blob.service.exist?(blob.key)).to be(false)
  end

  describe 'serving stored files' do
    let(:blob) do
      ActiveStorage::Blob.create_and_upload!(io: StringIO.new('hello'), filename: 'hello.txt', content_type: 'text/plain')
    end
    let(:helpers) { Rails.application.routes.url_helpers }

    it 'redirects to the file' do
      get helpers.rails_blob_path(blob, only_path: true)

      expect(response).to have_http_status(:found)
    end

    it 'serves the file through the proxy for GET and HEAD' do
      get helpers.rails_storage_proxy_path(blob, only_path: true)
      expect(response).to have_http_status(:ok)

      head helpers.rails_storage_proxy_path(blob, only_path: true)
      expect(response).to have_http_status(:ok)
    end
  end
end
