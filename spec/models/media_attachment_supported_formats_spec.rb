# frozen_string_literal: true

require 'rails_helper'

# 画像・動画・音声として扱う形式は、MIMEタイプの一覧で決める(動画と音声はMastodonと同じ一覧)
RSpec.describe MediaAttachment do
  def remote(content_type)
    media_type = MediaTypeDetector.determine(content_type)
    build(:media_attachment, media_type: media_type, content_type: content_type,
                             remote_url: 'https://files.remote.example/media/1', file_name: '1')
  end

  it 'keeps audio from other servers as audio' do
    %w[audio/mp4 audio/aac audio/webm audio/x-m4a audio/x-wav audio/mpeg audio/ogg audio/opus].each do |content_type|
      media = remote(content_type)

      expect(media).to be_valid
      expect(media.media_type).to eq('audio'), "#{content_type} became #{media.media_type}"
      expect(media.supported_format?).to be true
    end
  end

  it 'keeps video from other servers as video' do
    %w[video/mp4 video/webm video/quicktime video/ogg video/x-msvideo].each do |content_type|
      media = remote(content_type)

      expect(media).to be_valid
      expect(media.media_type).to eq('video'), "#{content_type} became #{media.media_type}"
    end
  end

  it 'does not take a type of another kind with the same subtype' do
    media = remote('image/mp4')

    expect(media).to be_valid
    expect(media.media_type).to eq('document')
  end

  it 'accepts an uploaded audio/mp4 file' do
    media = build(:media_attachment, :audio, content_type: 'audio/mp4', remote_url: nil)
    media.valid?

    expect(media.errors[:content_type]).to be_empty
  end

  it 'rejects an uploaded file of an unknown type' do
    media = build(:media_attachment, :audio, content_type: 'audio/x-unknown', remote_url: nil)
    media.valid?

    expect(media.errors[:content_type]).to be_present
  end
end
