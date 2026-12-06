# frozen_string_literal: true

require 'rails_helper'

# 他サーバの添付の注目点(focalPoint)を取り込み、APIの meta.focus で返す
# (Mastodonの ActivityPub::Parser::MediaAttachmentParser#focus と同じ)
RSpec.describe 'The focalPoint of attachments from other servers', type: :request do
  let(:author) { create(:actor, :remote, domain: 'remote.example', ap_id: 'https://remote.example/users/alice') }
  let(:photo_url) { 'https://files.remote.example/photo.png' }

  def document(url, **extra)
    { 'type' => 'Document', 'mediaType' => 'image/png', 'url' => url, 'name' => 'A photo' }.merge(extra.transform_keys(&:to_s))
  end

  def focus_of(status)
    get "/api/v1/statuses/#{status.id}"
    expect(response).to have_http_status(:ok)
    response.parsed_body['media_attachments'].map { |media| media.dig('meta', 'focus') }
  end

  describe 'a new post' do
    def import(attachment)
      data = { 'id' => 'https://remote.example/notes/1', 'type' => 'Note', 'attributedTo' => author.ap_id,
               'content' => '<p>Photo</p>', 'published' => Time.current.iso8601,
               'to' => ['https://www.w3.org/ns/activitystreams#Public'], 'attachment' => attachment }
      RemoteStatusImporter.new(data, author, pushed: true).import!
    end

    it 'keeps the focalPoint of an attachment' do
      status = import([document(photo_url, focalPoint: [0.5, -0.25])])

      expect(focus_of(status)).to eq([{ 'x' => 0.5, 'y' => -0.25 }])
    end

    it 'keeps the point inside -1.0 to 1.0 and skips a focalPoint it cannot read' do
      status = import([document(photo_url, focalPoint: [3, -7]), document('https://files.remote.example/2.png', focalPoint: 'middle')])

      expect(focus_of(status)).to eq([{ 'x' => 1.0, 'y' => -1.0 }, nil])
    end
  end

  describe 'an edit of a post' do
    let(:status) do
      create(:activity_pub_object, :remote, actor: author, ap_id: 'https://remote.example/notes/2',
                                            content: '<p>first</p>', published_at: 3.hours.ago)
    end

    before do
      create(:media_attachment, actor: author, object: status, remote_url: photo_url, description: 'A photo',
                                metadata: { focus_x: 0.0, focus_y: 0.0 }.to_json)
    end

    def edit(attachment)
      data = { 'id' => status.ap_id, 'type' => 'Note', 'content' => '<p>first</p>', 'updated' => 1.hour.ago.iso8601,
               'attachment' => attachment }
      RemoteStatusUpdater.new(status, data).apply_edit!
    end

    it 'changes the focalPoint of an attachment that stays, without counting it as an edit' do
      expect(edit([document(photo_url, focalPoint: [0.75, 0.5])])).to be(false)

      expect(focus_of(status)).to eq([{ 'x' => 0.75, 'y' => 0.5 }])
      expect(status.reload.edited_at).to be_nil
      expect(status.status_edits).to be_empty
    end

    it 'keeps the focalPoint when the edit no longer has one' do
      edit([document(photo_url)])

      expect(focus_of(status)).to eq([{ 'x' => 0.0, 'y' => 0.0 }])
    end

    it 'keeps the focalPoint of an attachment the edit adds' do
      edit([document(photo_url), document('https://files.remote.example/added.png', focalPoint: [-0.5, 0.5])])

      expect(focus_of(status)).to eq([{ 'x' => 0.0, 'y' => 0.0 }, { 'x' => -0.5, 'y' => 0.5 }])
    end
  end
end
