# frozen_string_literal: true

require 'rails_helper'

# media_proxyは他サーバの投稿に付いたメディアだけを中継し、取り込みのジョブを重ねて積まない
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
end
