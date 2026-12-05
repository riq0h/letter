# frozen_string_literal: true

require 'rails_helper'
require 'vips'

# プロフィールの変更を他サーバへ配るUpdate。1回の保存で変えたものは、1回のUpdateにまとめる
# (MastodonのActivityPub::UpdateDistributionWorkerと同じく、5秒待ってから送る)
RSpec.describe 'Distributing profile changes', type: :request do
  include ActiveJob::TestHelper
  include ActiveSupport::Testing::TimeHelpers

  let(:user) { create(:actor) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Test App', redirect_uri: 'https://localhost', confidential: false)
  end
  let(:access_token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application,
                                    scopes: 'read write follow', expires_in: 2.hours)
  end
  let(:auth) { { 'Authorization' => "Bearer #{access_token.token}" } }
  let(:image_files) { [] }

  before do
    # まだ送っていないことの印を覚えておけるよう、値を保存するキャッシュにする
    allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
  end

  after { image_files.each(&:close!) }

  def update_credentials(params)
    patch '/api/v1/accounts/update_credentials', params: params, headers: auth
  end

  def png_upload
    file = Tempfile.new(['profile', '.png'])
    image_files << file
    Vips::Image.black(16, 16).write_to_file(file.path)
    Rack::Test::UploadedFile.new(file.path, 'image/png')
  end

  it 'sends one Update when the avatar, the header and the name change together' do
    expect { update_credentials(avatar: png_upload, header: png_upload, display_name: 'New name') }
      .to have_enqueued_job(SendProfileUpdateJob).with(user.id).exactly(:once)

    expect(response).to have_http_status(:ok)
    expect(user.reload.avatar).to be_attached
    expect(user.header).to be_attached
  end

  it 'waits a few seconds before sending, so that changes in a row go out together' do
    freeze_time do
      expect { update_credentials(display_name: 'New name') }
        .to have_enqueued_job(SendProfileUpdateJob).with(user.id).at(5.seconds.from_now)
    end
  end

  it 'sends another Update for a change made after the previous one was sent' do
    update_credentials(display_name: 'First')
    perform_enqueued_jobs(only: SendProfileUpdateJob)

    expect { update_credentials(display_name: 'Second') }.to have_enqueued_job(SendProfileUpdateJob).with(user.id)
  end
end
