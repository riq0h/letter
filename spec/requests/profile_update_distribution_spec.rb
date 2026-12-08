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

  # プロフィールを保存する操作が成功するたびに、値が変わらなくても Update を配る(Mastodonと同じ)。
  # 連合の文書にはコードで決まる項目もあるので、保存し直せば他サーバへ今の文書が届く
  describe 'saving the profile without changing it' do
    it 'sends an Update from update_credentials' do
      expect { update_credentials(display_name: user.display_name) }
        .to have_enqueued_job(SendProfileUpdateJob).with(user.id).exactly(:once)
      expect(response).to have_http_status(:ok)
    end

    it 'sends an Update from /api/v1/profile' do
      expect { patch '/api/v1/profile', params: { note: user.note.to_s }, headers: auth }
        .to have_enqueued_job(SendProfileUpdateJob).with(user.id).exactly(:once)
      expect(response).to have_http_status(:ok)
    end

    %i[avatar header].each do |kind|
      it "sends an Update when removing the #{kind} while none is set" do
        expect { delete "/api/v1/profile/#{kind}", headers: auth }
          .to have_enqueued_job(SendProfileUpdateJob).with(user.id).exactly(:once)
        expect(response).to have_http_status(:ok)
      end
    end
  end

  it 'sends a single Update when /api/v1/profile changes a value' do
    expect { put '/api/v1/profile', params: { display_name: 'New name', show_media: 'false' }, headers: auth }
      .to have_enqueued_job(SendProfileUpdateJob).with(user.id).exactly(:once)
    expect(user.reload.display_name).to eq('New name')
  end

  it 'sends nothing when the profile is not saved' do
    expect { update_credentials(display_name: 'a' * 501) }.not_to have_enqueued_job(SendProfileUpdateJob)
    expect(response).to have_http_status(:unprocessable_content)

    text = Tempfile.new(['profile', '.png'])
    image_files << text
    text.write('not an image')
    text.flush
    expect { patch '/api/v1/profile', params: { avatar: Rack::Test::UploadedFile.new(text.path, 'image/png') }, headers: auth }
      .not_to have_enqueued_job(SendProfileUpdateJob)
    expect(response).to have_http_status(:unprocessable_content)
  end

  describe 'the config page' do
    let(:user) { create(:actor, password: 'correct-horse-battery') }

    before { post '/login', params: { username: user.username, password: 'correct-horse-battery' } }

    def save_config(actor: nil)
      patch '/config', params: { config: { instance_name: 'letter' }, actor: actor }.compact
    end

    it 'sends an Update when the profile is saved without changes' do
      expect { save_config(actor: { display_name: user.display_name, note: user.note.to_s }) }
        .to have_enqueued_job(SendProfileUpdateJob).with(user.id).exactly(:once)
      expect(response).to redirect_to('/config')
    end

    it 'sends a single Update when the profile changes' do
      expect { save_config(actor: { display_name: 'New name', also_known_as: 'https://old.example/users/hana' }) }
        .to have_enqueued_job(SendProfileUpdateJob).with(user.id).exactly(:once)
      expect(user.reload.display_name).to eq('New name')
    end

    it 'sends nothing when the profile is not saved' do
      expect { save_config(actor: { display_name: 'a' * 501 }) }.not_to have_enqueued_job(SendProfileUpdateJob)
      expect(response).to have_http_status(:unprocessable_content)
    end

    it 'sends nothing when only the instance settings are saved' do
      expect { save_config }.not_to have_enqueued_job(SendProfileUpdateJob)
      expect(response).to redirect_to('/config')
    end
  end
end
