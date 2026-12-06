# frozen_string_literal: true

require 'rails_helper'

# 他サーバの添付のうち、取り込んでこのサーバから配るのは画像・動画・音声だけ。PDFなどの文書は取り込まず、
# 元のURLへのリンクのままにする(Mastodonは種類の分からない添付を取り込まない)
RSpec.describe RemoteMediaDownloadJob do
  let(:job) { described_class.new }

  before do
    allow(job).to receive_messages(validate_url_for_ssrf!: true, download_to_tempfile: nil)
  end

  it 'does not copy a document attached to a post of another server' do
    document = create(:media_attachment, media_type: 'document', content_type: 'application/pdf', file_name: 'paper.pdf',
                                         remote_url: 'https://files.remote.example/media/paper.pdf')

    job.perform(document.id)

    expect(job).not_to have_received(:download_to_tempfile)
  end

  it 'still copies an image' do
    image = create(:media_attachment, remote_url: 'https://files.remote.example/media/photo.png')

    job.perform(image.id)

    expect(job).to have_received(:download_to_tempfile).with(image.remote_url, described_class::MAX_IMAGE_SIZE)
  end
end
