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
end
