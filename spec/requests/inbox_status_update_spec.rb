# frozen_string_literal: true

require 'rails_helper'

# 他サーバの投稿の更新(Update)は、MastodonのProcessStatusUpdateServiceと同じように反映する。
# 編集なら添付を取得元のURLで突き合わせ、編集前の内容を履歴に残し、ハッシュタグを合わせる。
# 遅れて届いた古い更新や、編集ではない更新(投票の票数など)では本文や添付に触れない
RSpec.describe 'Updates of a remote post received in the inbox', type: :request do
  include ActiveJob::TestHelper

  let(:author) { create(:actor, :remote, domain: 'origin.example', ap_id: 'https://origin.example/users/alice') }
  let(:status) do
    create(:activity_pub_object, :remote, actor: author, ap_id: 'https://origin.example/notes/1',
                                          content: '<p>first</p>', published_at: 3.hours.ago)
  end
  let(:photo_url) { 'https://files.origin.example/photo.jpg' }
  let!(:photo) do
    create(:media_attachment, actor: author, object: status, remote_url: photo_url, description: 'A photo')
  end
  let(:headers) do
    { 'Content-Type' => 'application/activity+json',
      'Signature' => %(keyId="#{author.ap_id}#main-key",algorithm="rsa-sha256",headers="(request-target) host date",signature="x") }
  end

  before do
    allow(HttpSignatureVerifier).to receive(:new).and_return(instance_double(HttpSignatureVerifier, verify!: true))
  end

  def attachment(url, type: 'Document', **extra)
    { 'type' => type, 'url' => url }.merge(extra.transform_keys(&:to_s))
  end

  def note(**fields)
    { 'id' => status.ap_id, 'type' => 'Note', 'attributedTo' => author.ap_id, 'content' => '<p>first</p>',
      'attachment' => [attachment(photo_url, mediaType: 'image/jpeg', name: 'A photo')],
      'to' => ['https://www.w3.org/ns/activitystreams#Public'] }.merge(fields.transform_keys(&:to_s))
  end

  def deliver(object)
    activity = { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => "#{status.ap_id}#updates/#{SecureRandom.hex(4)}",
                 'type' => 'Update', 'actor' => author.ap_id, 'object' => object }
    post '/inbox', params: activity.to_json, headers: headers
    expect(response).to have_http_status(:accepted)
  end

  describe 'attachments' do
    it 'keeps an attachment that the edit still has, with the file already taken in' do
      deliver(note(content: '<p>second</p>', updated: 1.hour.ago.iso8601))

      expect(status.reload.content).to eq('<p>second</p>')
      expect(status.ordered_media_attachments).to eq([photo])
      expect(MediaAttachment.exists?(photo.id)).to be(true)
    end

    it 'updates the description of an attachment that stays' do
      deliver(note(updated: 1.hour.ago.iso8601,
                   attachment: [attachment(photo_url, mediaType: 'image/jpeg', name: 'A better description')]))

      expect(photo.reload.description).to eq('A better description')
      expect(status.reload.edited_at).to be_present
    end

    # 言語付きの文字列(rdf:langString)は { '@value' => ... } の形で届く。配列で届くこともある
    # (Mastodonの JsonLdHelper#first_lang_string と同じ読み方)
    it 'reads a description sent as a language-tagged text or as a list' do
      deliver(note(updated: 2.hours.ago.iso8601,
                   attachment: [attachment(photo_url, mediaType: 'image/jpeg',
                                                      summary: { '@value' => 'Tagged text', '@language' => 'en' })]))
      expect(photo.reload.description).to eq('Tagged text')

      deliver(note(updated: 1.hour.ago.iso8601,
                   attachment: [attachment(photo_url, mediaType: 'image/jpeg', name: ['First of a list', 'Second'])]))
      expect(photo.reload.description).to eq('First of a list')
    end

    it 'adds a new attachment by the same rules as a new post (Image type, no mediaType) and queues its download' do
      added_url = 'https://files.origin.example/added.jpg'

      expect do
        deliver(note(updated: 1.hour.ago.iso8601,
                     attachment: [attachment(added_url, type: 'Image'), attachment(photo_url, name: 'A photo')]))
      end.to have_enqueued_job(RemoteMediaDownloadJob).exactly(:once)

      added = status.reload.media_attachments.find_by(remote_url: added_url)
      expect(added).to have_attributes(content_type: 'image/jpeg', media_type: 'image')
      expect(status.ordered_media_attachments).to eq([added, photo])
    end

    it 'takes an attachment the edit removed off the post, but keeps it for the history' do
      deliver(note(updated: 1.hour.ago.iso8601, attachment: []))

      expect(status.reload.ordered_media_attachments).to be_empty
      expect(MediaAttachment.exists?(photo.id)).to be(true)
      expect(status.status_edits.first.media_ids).to eq([photo.id])
    end

    it 'does not touch the attachments for an update that is not an edit (the tallies of a poll, for example)' do
      expect { deliver(note(attachment: [])) }.not_to(change { status.reload.ordered_media_attachments.map(&:id) })
      expect(MediaAttachment.exists?(photo.id)).to be(true)
    end
  end

  describe 'the order of edits' do
    it 'ignores an edit older than the one it already has' do
      deliver(note(content: '<p>third</p>', updated: 1.hour.ago.iso8601))
      deliver(note(content: '<p>second</p>', updated: 2.hours.ago.iso8601))

      expect(status.reload.content).to eq('<p>third</p>')
      expect(status.status_edits.count).to eq(1)
    end

    it 'ignores an update without an edit time once the post has been edited' do
      deliver(note(content: '<p>second</p>', updated: 1.hour.ago.iso8601))
      deliver(note(content: '<p>first</p>'))

      expect(status.reload.content).to eq('<p>second</p>')
    end

    it 'does not change the text for an update without an edit time' do
      deliver(note(content: '<p>changed quietly</p>'))

      expect(status.reload.content).to eq('<p>first</p>')
      expect(status.edited_at).to be_nil
    end
  end

  describe 'the history' do
    it 'keeps the version before each edit, at the time of the edit' do
      first_edit = 2.hours.ago.change(usec: 0)
      second_edit = 1.hour.ago.change(usec: 0)

      deliver(note(content: '<p>second</p>', updated: first_edit.iso8601))
      deliver(note(content: '<p>third</p>', updated: second_edit.iso8601))

      edits = status.status_edits.order(:created_at)
      expect(edits.pluck(:content)).to eq(['<p>first</p>', '<p>second</p>'])
      expect(edits.map(&:created_at)).to eq([first_edit, second_edit])
      expect(status.reload.edited_at).to eq(second_edit)
    end

    it 'does not count an update that changes nothing shown as an edit' do
      deliver(note(updated: 1.hour.ago.iso8601))

      expect(status.reload.edited_at).to be_nil
      expect(status.status_edits).to be_empty
    end
  end

  # 受け取った投稿の本文は、届いたまま保存する。編集でも書き換えない
  describe 'the form of the text' do
    let(:document_content) { '<p>It&#39;s a plain note, see https://docs.example/page</p>' }
    let(:status) do
      create(:activity_pub_object, :remote, actor: author, ap_id: 'https://origin.example/notes/1',
                                            content: document_content, published_at: 3.hours.ago)
    end

    it 'does not count an update with the same text as an edit' do
      owner = create(:actor, username: 'owner', local: true)
      create(:reblog, actor: owner, object: status)
      expect(status.reload.content).to eq(document_content)

      expect { deliver(note(content: document_content, updated: 1.hour.ago.iso8601)) }
        .not_to(change { status.reload.content })

      expect(status.edited_at).to be_nil
      expect(status.status_edits).to be_empty
      expect(Notification.where(notification_type: 'update')).not_to exist
    end

    it 'saves the edited text as it arrived, in the same form as the text of a new post' do
      edited = '<p>It&#39;s an edited note, see https://docs.example/other</p>'
      fresh = create(:activity_pub_object, :remote, actor: author, ap_id: 'https://origin.example/notes/2', content: edited)

      deliver(note(content: edited, updated: 1.hour.ago.iso8601))

      expect(status.reload.content).to eq(fresh.reload.content)
      expect(status.content).to eq(edited)
      expect(status.status_edits.count).to eq(1)
    end
  end

  describe 'hashtags' do
    it 'adds the hashtags the edit added and removes the ones it removed' do
      kept = create(:tag, name: 'kept')
      removed = create(:tag, name: 'removed')
      [kept, removed].each { |tag| ObjectTag.create!(object: status, tag: tag) }

      deliver(note(content: '<p>second #kept #added</p>', updated: 1.hour.ago.iso8601,
                   tag: [{ 'type' => 'Hashtag', 'name' => '#kept' }, { 'type' => 'Hashtag', 'name' => '#added' }]))

      expect(status.reload.tags.pluck(:name)).to contain_exactly('kept', 'added')
    end
  end

  describe 'notifications' do
    it 'tells the user of this server who boosted the post that it was edited, once per edit' do
      owner = create(:actor, username: 'owner', local: true)
      create(:reblog, actor: owner, object: status)
      create(:reblog, actor: create(:actor, :remote, domain: 'far.example'), object: status)

      deliver(note(content: '<p>second</p>', updated: 2.hours.ago.iso8601))
      first = Notification.find_by(account: owner, notification_type: 'update')
      deliver(note(content: '<p>third</p>', updated: 1.hour.ago.iso8601))

      updates = Notification.where(notification_type: 'update')
      expect(first).to have_attributes(from_account_id: author.id, activity_id: status.id.to_s)
      expect(updates.pluck(:account_id)).to eq([owner.id])
      expect(updates.first.id).not_to eq(first.id)
    end

    it 'does not notify for an update that is not an edit' do
      owner = create(:actor, username: 'owner', local: true)
      create(:reblog, actor: owner, object: status)

      deliver(note)

      expect(Notification.where(notification_type: 'update')).not_to exist
    end
  end

  it 'does not apply an edit that cannot be saved, and still accepts it' do
    allow_any_instance_of(ActivityPubObject).to receive(:save!).and_raise(ActiveRecord::RecordInvalid.new(status))

    deliver(note(content: '<p>second</p>', updated: 1.hour.ago.iso8601))

    expect(status.reload.content).to eq('<p>first</p>')
    expect(status.status_edits).to be_empty
  end
end
