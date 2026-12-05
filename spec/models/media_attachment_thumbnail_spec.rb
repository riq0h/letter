# frozen_string_literal: true

require 'rails_helper'

# 他サーバの動画のサムネイルは、ファイルを取り込んでから作る
RSpec.describe MediaAttachment do
  include ActiveJob::TestHelper

  it 'does not queue a thumbnail for a remote video that is not downloaded yet' do
    expect { create(:media_attachment, :video, remote_url: 'https://files.remote.example/clip.mp4') }
      .not_to have_enqueued_job(GenerateVideoThumbnailJob)
  end

  it 'queues a thumbnail for a Bluesky video, whose thumbnail comes from a fixed host' do
    expect do
      create(:media_attachment, :video,
             remote_url: 'https://bridge.example.bsky.network/xrpc/com.atproto.sync.getBlob?did=did:plc:abc&cid=bafy')
    end.to have_enqueued_job(GenerateVideoThumbnailJob)
  end

  it 'queues a thumbnail for an uploaded video without one' do
    media = build(:media_attachment, :video, remote_url: nil)
    media.file.attach(io: StringIO.new('video'), filename: 'clip.mp4', content_type: 'video/mp4')

    expect { media.save! }.to have_enqueued_job(GenerateVideoThumbnailJob)
  end
end
