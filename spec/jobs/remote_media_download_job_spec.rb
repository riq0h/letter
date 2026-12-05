# frozen_string_literal: true

require 'rails_helper'
require 'vips'

RSpec.describe RemoteMediaDownloadJob do
  let(:job) { described_class.new }
  let(:image_data) do
    red = Vips::Image.black(16, 16).new_from_image([220, 30, 30])
    blue = Vips::Image.black(16, 16).new_from_image([30, 30, 220])
    red.join(blue, :horizontal).copy(interpretation: :srgb).write_to_buffer('.png')
  end

  before do
    allow(job).to receive(:validate_url_for_ssrf!).and_return(true)
    allow(job).to receive(:download_to_tempfile) do
      Tempfile.new(['remote_media', '.bin'], binmode: true).tap do |file|
        file.write(image_data)
        file.rewind
      end
    end
  end

  # 相手サーバがblurhashを送ってこなかった画像は、取り込んだ画像から計算する
  it 'computes the blurhash of an image the origin server sent without one' do
    media = create(:media_attachment)
    expect(media.blurhash).to eq(BlurhashGenerator::PLACEHOLDER)

    job.perform(media.id)

    media.reload
    expect(media.file).to be_attached
    expect(media.blurhash).not_to eq(BlurhashGenerator::PLACEHOLDER)
    expect(Blurhash.components(media.blurhash)).to eq([4, 4])
  end

  it 'keeps the blurhash the origin server sent' do
    media = create(:media_attachment, blurhash: 'LEHV6nWB2yk8pyo0adR*.7kCMdnj')

    job.perform(media.id)

    expect(media.reload.blurhash).to eq('LEHV6nWB2yk8pyo0adR*.7kCMdnj')
  end

  it 'does not download a file of a type the server cannot handle' do
    media = create(:media_attachment, content_type: 'application/octet-stream',
                                      remote_url: 'https://remote.example/files/3f2a9c', file_name: '3f2a9c')

    job.perform(media.id)

    expect(job).not_to have_received(:download_to_tempfile)
    expect(media.reload.file).not_to be_attached
  end

  it 'keeps the file another process attached while it was downloading' do
    media = create(:media_attachment)
    allow(job).to receive(:download_to_tempfile) do
      MediaAttachment.find(media.id).file.attach(io: StringIO.new(image_data), filename: 'first.png',
                                                 content_type: 'image/png')
      Tempfile.new(['remote_media', '.bin'], binmode: true).tap do |file|
        file.write(image_data)
        file.rewind
      end
    end

    job.perform(media.id)

    expect(media.reload.file.filename.to_s).to eq('first.png')
    expect(ActiveStorage::Attachment.where(record: media).count).to eq(1)
    expect(ActiveStorage::Blob.count).to eq(1)
  end

  it 'discards the downloaded file when the media is deleted while downloading' do
    media = create(:media_attachment)
    allow(job).to receive(:download_to_tempfile) do
      MediaAttachment.where(id: media.id).delete_all
      Tempfile.new(['remote_media', '.bin'], binmode: true).tap do |file|
        file.write(image_data)
        file.rewind
      end
    end

    job.perform(media.id)

    expect(ActiveStorage::Blob.count).to eq(0)
  end

  it 'runs one job at a time for the same media' do
    expect(described_class.concurrency_limit).to eq(1)
    expect(described_class.new(42).concurrency_key).to end_with('42')
  end

  describe 'downloading' do
    let(:downloader) { described_class.new }
    let(:url) { 'https://files.remote.example/media/clip.mp4' }

    before { allow(downloader).to receive(:validate_url_for_ssrf!).and_return(true) }

    it 'writes the file to a temporary file through the common client, with a size limit and no HEAD request' do
      allow(OutboundHttp).to receive(:get) do |_url, **options|
        options[:to].write('video bytes')
        OutboundHttp::Response.new(code: 200)
      end
      allow(OutboundHttp).to receive(:request).and_call_original

      tempfile = downloader.send(:download_to_tempfile, url, 300.megabytes)

      expect(tempfile.read).to eq('video bytes')
      expect(OutboundHttp).to have_received(:get).once
                                                 .with(url, hash_including(headers: { 'User-Agent' => InstanceConfig.user_agent(:web) },
                                                                           open_timeout: 10, read_timeout: 60, max_body_size: 300.megabytes))
      expect(OutboundHttp).not_to have_received(:request)
    ensure
      tempfile&.close!
    end

    it 'follows a redirect, checking the address of every hop' do
      moved = 'https://cdn.remote.example/clip.mp4'
      allow(OutboundHttp).to receive(:get).with(url, anything)
                                          .and_return(OutboundHttp::Response.new(code: 302, headers: { 'Location' => moved }))
      allow(OutboundHttp).to receive(:get).with(moved, anything) do |_url, **options|
        options[:to].write('moved bytes')
        OutboundHttp::Response.new(code: 200)
      end

      tempfile = downloader.send(:download_to_tempfile, url, 300.megabytes)

      expect(tempfile.read).to eq('moved bytes')
      expect(downloader).to have_received(:validate_url_for_ssrf!).with(moved)
    ensure
      tempfile&.close!
    end

    it 'gives up on a file over the limit' do
      allow(OutboundHttp).to receive(:get).and_raise(OutboundHttp::BodyTooLargeError, 'Body size exceeds limit')

      expect(downloader.send(:download_to_tempfile, url, 30.megabytes)).to be_nil
    end

    it 'gives up when the server answers with an error' do
      allow(OutboundHttp).to receive(:get).and_return(OutboundHttp::Response.new(code: 404, body: 'not found'))

      expect(downloader.send(:download_to_tempfile, url, 30.megabytes)).to be_nil
    end

    it 'allows audio the same size as video' do
      audio = create(:media_attachment, media_type: 'audio', content_type: 'audio/mpeg', file_name: 'talk.mp3',
                                        remote_url: 'https://files.remote.example/media/talk.mp3')
      allow(downloader).to receive(:download_to_tempfile).and_return(nil)

      downloader.perform(audio.id)

      expect(downloader).to have_received(:download_to_tempfile).with(audio.remote_url, described_class::MAX_VIDEO_SIZE)
    end
  end
end
