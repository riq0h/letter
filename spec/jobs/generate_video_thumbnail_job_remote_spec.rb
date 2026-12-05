# frozen_string_literal: true

require 'rails_helper'

# 他サーバの動画のURLはffmpegに渡さない
RSpec.describe GenerateVideoThumbnailJob do
  it 'does not hand the URL of a remote video that is not downloaded to ffmpeg' do
    media = create(:media_attachment, :video, remote_url: 'https://files.remote.example/clip.m3u8')
    allow(VideoFrameExtractor).to receive(:extract)
    # 動画のホスト名が公開のアドレスに解決できる場合でも渡さない
    allow(Resolv).to receive(:getaddresses).and_return(['93.184.216.34'])

    described_class.new.perform(media.id)

    expect(VideoFrameExtractor).not_to have_received(:extract)
    expect(media.reload.thumbnail).not_to be_attached
  end

  it 'fetches the thumbnail of a Bluesky video through the common client, with a size limit' do
    job = described_class.new
    allow(job).to receive(:validate_url_for_ssrf!).and_return(true)
    allow(OutboundHttp).to receive(:get).and_return(OutboundHttp::Response.new(code: 200, body: 'jpeg bytes'))

    io = job.send(:fetch_bluesky_thumbnail, 'https://video.bsky.app/watch?did=did%3Aplc%3Aabc&cid=bafy123')

    expect(io.string).to eq('jpeg bytes')
    expect(OutboundHttp).to have_received(:get)
      .with('https://video.bsky.app/watch/did%3Aplc%3Aabc/bafy123/thumbnail.jpg', hash_including(max_body_size: 32.megabytes))
  end

  it 'hands a downloaded video to ffmpeg as a file, without loading it into memory' do
    media = create(:media_attachment, :video)
    media.file.attach(io: StringIO.new('video bytes'), filename: 'clip.mp4', content_type: 'video/mp4')
    allow_any_instance_of(ActiveStorage::Blob).to receive(:download).with(no_args).and_raise('loaded the whole video')
    seen = nil
    allow(VideoFrameExtractor).to receive(:extract) do |input_path, _output_path|
      seen = File.binread(input_path)
      false
    end

    described_class.new.send(:extract_frame_from_local_video, media)

    expect(seen).to eq('video bytes')
  end
end
