# frozen_string_literal: true

require 'rails_helper'

# media_proxyは他サーバの投稿に付いたメディアだけを中継し、取り込みのジョブを重ねて積まない。
# フォロワー限定・ダイレクトの投稿のメディアは、APIが返す署名付きのURLでだけ中継する
RSpec.describe 'Media proxy' do # rubocop:disable RSpec/DescribeClass
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:remote_actor) { create(:actor, :remote) }
  let(:remote_post) { create(:activity_pub_object, :remote, actor: remote_actor) }

  it 'redirects to the remote file for media of a remote post' do
    media = create(:media_attachment, actor: remote_actor, object: remote_post,
                                      remote_url: 'https://files.remote.example/a.jpg')

    get "/media_proxy/#{media.id}"
    expect(response).to redirect_to('https://files.remote.example/a.jpg')

    get "/media_proxy/#{media.id}/small"
    expect(response).to redirect_to('https://files.remote.example/a.jpg')
  end

  it 'does not serve media of a local post' do
    direct_post = create(:activity_pub_object, actor: owner, local: true, visibility: 'direct')
    media = build(:media_attachment, actor: owner, object: direct_post, remote_url: nil)
    media.file.attach(io: StringIO.new('image'), filename: 'secret.jpg', content_type: 'image/jpeg')
    media.save!

    get "/media_proxy/#{media.id}"
    expect(response).to have_http_status(:not_found)

    get "/media_proxy/#{media.id}/small"
    expect(response).to have_http_status(:not_found)
  end

  it 'does not serve media that is not attached to a post' do
    media = create(:media_attachment, actor: remote_actor, object: nil)

    get "/media_proxy/#{media.id}"
    expect(response).to have_http_status(:not_found)

    get "/media_proxy/#{media.id}/small"
    expect(response).to have_http_status(:not_found)
  end

  it 'redirects to the stored file once the media is downloaded' do
    media = create(:media_attachment, actor: remote_actor, object: remote_post)
    media.file.attach(io: StringIO.new('image'), filename: 'a.jpg', content_type: 'image/jpeg')

    get "/media_proxy/#{media.id}"

    expect(response).to have_http_status(:found)
    expect(response.location).not_to eq(media.remote_url)
  end

  it 'does not queue a download for a format the server cannot handle' do
    media = create(:media_attachment, actor: remote_actor, object: remote_post, content_type: 'application/octet-stream',
                                      remote_url: 'https://files.remote.example/3f2a9c', file_name: '3f2a9c')

    expect { get "/media_proxy/#{media.id}" }.not_to have_enqueued_job(RemoteMediaDownloadJob)
    expect(response).to redirect_to('https://files.remote.example/3f2a9c')
  end

  it 'does not redirect to a remote URL that is not http(s)' do
    media = create(:media_attachment, actor: remote_actor, object: remote_post,
                                      remote_url: 'ftp://files.remote.example/a.jpg')

    get "/media_proxy/#{media.id}"
    expect(response).to have_http_status(:not_found)

    get "/media_proxy/#{media.id}/small"
    expect(response).to have_http_status(:not_found)
  end

  it 'queues the download only once while the media is requested repeatedly' do
    media = create(:media_attachment, actor: remote_actor, object: remote_post)
    allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)

    expect do
      3.times { get "/media_proxy/#{media.id}" }
    end.to have_enqueued_job(RemoteMediaDownloadJob).with(media.id).exactly(:once)
  end

  describe 'media of followers-only and direct posts' do
    let(:application) do
      Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback', confidential: false)
    end
    let(:token) do
      Doorkeeper::AccessToken.create!(resource_owner_id: owner.id, application: application, scopes: 'read',
                                      expires_in: 2.hours)
    end
    let(:auth) { { 'Authorization' => "Bearer #{token.token}" } }
    let(:private_post) { create(:activity_pub_object, :remote, actor: remote_actor, visibility: 'private') }
    let(:direct_post) { create(:activity_pub_object, :remote, actor: remote_actor, visibility: 'direct') }

    def path_of(url)
      URI.parse(url).path
    end

    before { create(:follow, actor: owner, target_actor: remote_actor, accepted: true) }

    it 'does not serve them by the plain id' do
      [private_post, direct_post].each do |post|
        media = create(:media_attachment, actor: remote_actor, object: post,
                                          remote_url: 'https://files.remote.example/secret.jpg')

        get "/media_proxy/#{media.id}"
        expect(response).to have_http_status(:not_found)

        get "/media_proxy/#{media.id}/small"
        expect(response).to have_http_status(:not_found)
      end
    end

    it 'does not queue a download when the plain id is requested' do
      media = create(:media_attachment, actor: remote_actor, object: private_post)

      expect { get "/media_proxy/#{media.id}" }.not_to have_enqueued_job(RemoteMediaDownloadJob)
    end

    it 'serves them through the URL the API returns' do
      media = create(:media_attachment, actor: remote_actor, object: private_post,
                                        remote_url: 'https://files.remote.example/secret.jpg')

      get "/api/v1/statuses/#{private_post.id}", headers: auth
      expect(response).to have_http_status(:ok)
      attachment = response.parsed_body['media_attachments'].first
      signature = MediaAttachment.proxy_token(media.id)
      expect(signature).to match(/\A[0-9a-f]{32}\z/)
      expect(path_of(attachment['url'])).to eq("/media_proxy/#{media.id}-#{signature}")
      expect(path_of(attachment['preview_url'])).to eq("/media_proxy/#{media.id}-#{signature}/small")

      get path_of(attachment['url'])
      expect(response).to redirect_to('https://files.remote.example/secret.jpg')

      get path_of(attachment['preview_url'])
      expect(response).to redirect_to('https://files.remote.example/secret.jpg')
    end

    it 'rejects a signature made for another media or a malformed id' do
      media = create(:media_attachment, actor: remote_actor, object: private_post)
      other = create(:media_attachment, actor: remote_actor, object: direct_post)

      get "/media_proxy/#{media.id}-#{MediaAttachment.proxy_token(other.id)}"
      expect(response).to have_http_status(:not_found)

      get "/media_proxy/#{media.id}-"
      expect(response).to have_http_status(:not_found)

      get "/media_proxy/#{media.id}-#{'0' * 32}"
      expect(response).to have_http_status(:not_found)
    end

    it 'keeps the plain id in the API for media of public and unlisted posts' do
      unlisted_post = create(:activity_pub_object, :remote, actor: remote_actor, visibility: 'unlisted')
      media = create(:media_attachment, actor: remote_actor, object: unlisted_post)

      get "/api/v1/statuses/#{unlisted_post.id}", headers: auth

      attachment = response.parsed_body['media_attachments'].first
      expect(path_of(attachment['url'])).to eq("/media_proxy/#{media.id}")
      expect(path_of(attachment['preview_url'])).to eq("/media_proxy/#{media.id}/small")

      get "/media_proxy/#{media.id}"
      expect(response).to have_http_status(:found)
    end

    it 'still accepts a signed URL after the post became public' do
      media = create(:media_attachment, actor: remote_actor, object: private_post)
      signed = "/media_proxy/#{media.proxy_param}"
      private_post.update_column(:visibility, 'public')

      get signed
      expect(response).to have_http_status(:found)
    end
  end
end
