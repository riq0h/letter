# frozen_string_literal: true

require 'rails_helper'

# アップロードで受け付ける形式と大きさの上限は、MediaAttachmentモデルの検証と同じものを使う
RSpec.describe MediaAttachmentCreationService do
  let(:user) { create(:actor) }
  let(:service) { described_class.new(user: user) }

  # 無音のWAV(PCM 8kHz モノラル 16bit)
  def wav_bytes(samples = 800)
    data = "\x00\x00".b * samples
    header = ['RIFF', 36 + data.bytesize, 'WAVE', 'fmt ', 16, 1, 1, 8000, 16_000, 2, 16, 'data', data.bytesize]
    header.pack('a4Va4a4VvvVVvva4V') + data
  end

  def upload(bytes, filename, type)
    tempfile = Tempfile.new(['upload', File.extname(filename)], binmode: true)
    tempfile.write(bytes)
    tempfile.rewind
    ActionDispatch::Http::UploadedFile.new(filename: filename, type: type, tempfile: tempfile)
  end

  it 'accepts every type it advertises' do
    described_class::ALLOWED_MIME_TYPES.each do |mime_type|
      media_type = MediaTypeDetector.determine(mime_type)
      media = build(:media_attachment, media_type: media_type, content_type: mime_type, remote_url: nil)
      media.valid?

      expect(media.errors[:content_type]).to be_empty, "#{mime_type} is rejected by the model"
    end
  end

  it 'saves an uploaded WAV file as audio' do
    media = service.create_from_file(upload(wav_bytes, 'voice.wav', 'audio/wav'))

    expect(media).to be_persisted
    expect(media.media_type).to eq('audio')
  end

  it 'limits audio by the audio limit, not by the image limit' do
    stub_const('MediaAttachment::MAX_IMAGE_SIZE', 100)

    expect(service.create_from_file(upload(wav_bytes, 'voice.wav', 'audio/wav'))).to be_persisted
  end

  it 'rejects audio over the audio limit' do
    stub_const('MediaAttachment::MAX_AUDIO_SIZE', 100)

    expect { service.create_from_file(upload(wav_bytes, 'voice.wav', 'audio/wav')) }
      .to raise_error(ArgumentError, /File too large/)
  end

  describe 'an m4a recording' do
    let(:dir) { Dir.mktmpdir }

    before { skip 'ffmpeg not available' unless system('ffmpeg', '-version', out: File::NULL, err: File::NULL) }

    after { FileUtils.remove_entry(dir) }

    it 'is saved as audio' do
      path = File.join(dir, 'memo.m4a')
      system('ffmpeg', '-v', 'error', '-f', 'lavfi', '-i', 'anullsrc=r=8000:cl=mono', '-t', '1',
             '-c:a', 'aac', '-y', path, exception: true)

      media = service.create_from_file(upload(File.binread(path), 'memo.m4a', 'audio/x-m4a'))

      expect(media).to be_persisted
      expect(media.media_type).to eq('audio')
      expect(media.content_type).to be_in(MediaAttachment::AUDIO_MIME_TYPES)
    end
  end

  describe 'an Opus recording' do
    let(:dir) { Dir.mktmpdir }

    before do
      skip 'ffmpeg not available' unless system('ffmpeg', '-version', out: File::NULL, err: File::NULL)
      skip 'libopus not available' unless `ffmpeg -v error -encoders 2>/dev/null`.include?('libopus')
    end

    after { FileUtils.remove_entry(dir) }

    def opus_bytes(filename)
      path = File.join(dir, filename)
      system('ffmpeg', '-v', 'error', '-f', 'lavfi', '-i', 'anullsrc=r=48000:cl=mono', '-t', '1',
             '-c:a', 'libopus', '-f', 'ogg', '-y', path, exception: true)
      File.binread(path)
    end

    it 'is saved as audio when it is an .ogg file' do
      media = service.create_from_file(upload(opus_bytes('memo.ogg'), 'memo.ogg', 'audio/ogg'))

      expect(media).to be_persisted
      expect(media.media_type).to eq('audio')
      expect(media.content_type).to be_in(MediaAttachment::AUDIO_MIME_TYPES)
    end

    it 'is saved as audio when it is an .opus file' do
      media = service.create_from_file(upload(opus_bytes('memo.opus'), 'memo.opus', 'audio/opus'))

      expect(media).to be_persisted
      expect(media.media_type).to eq('audio')
    end

    it 'is saved as audio when the file is detected as audio/opus' do
      allow(Marcel::MimeType).to receive(:for).and_return('audio/opus')

      media = service.create_from_file(upload(opus_bytes('memo.opus'), 'memo.opus', 'audio/opus'))

      expect(media).to be_persisted
      expect(media.media_type).to eq('audio')
      expect(media.content_type).to eq('audio/opus')
    end
  end
end
