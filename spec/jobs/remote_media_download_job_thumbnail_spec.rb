# frozen_string_literal: true

require 'rails_helper'

# 他サーバの動画のサムネイルは、取り込んだあとに作る
RSpec.describe RemoteMediaDownloadJob do
  include ActiveJob::TestHelper

  it 'queues the thumbnail once a remote video is downloaded' do
    media = create(:media_attachment, :video, remote_url: 'https://files.remote.example/clip.mp4')
    job = described_class.new
    allow(job).to receive_messages(validate_url_for_ssrf!: true, detect_content_type: 'video/mp4')
    allow(job).to receive(:download_to_tempfile) do
      Tempfile.new(['remote_media', '.bin'], binmode: true).tap do |file|
        file.write('video')
        file.rewind
      end
    end

    expect { job.perform(media.id) }.to have_enqueued_job(GenerateVideoThumbnailJob).with(media.id)
  end
end
