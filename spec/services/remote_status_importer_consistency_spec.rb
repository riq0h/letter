# frozen_string_literal: true

require 'rails_helper'

# 他サーバの投稿は、投稿とそれに付くものを1つのトランザクションで保存する。受信(Create)でも取得でも同じものを保存する
RSpec.describe RemoteStatusImporter do
  include ActiveJob::TestHelper

  let!(:owner) { create(:actor, username: 'owner', local: true) }
  let(:author) { create(:actor, :remote, domain: 'remote.example', ap_id: 'https://remote.example/users/alice') }
  let(:note_id) { 'https://remote.example/notes/1' }
  let(:lock_error) { ActiveRecord::StatementInvalid.new('SQLite3::BusyException: database is locked') }

  def note(extra = {})
    { 'id' => note_id, 'type' => 'Note', 'attributedTo' => author.ap_id, 'content' => '<p>Hello</p>',
      'published' => Time.current.iso8601, 'to' => ['https://www.w3.org/ns/activitystreams#Public'],
      'attachment' => [{ 'type' => 'Document', 'mediaType' => 'image/png', 'url' => 'https://remote.example/media/1.png' }],
      'tag' => [{ 'type' => 'Mention', 'href' => owner.ap_id }, { 'type' => 'Hashtag', 'name' => '#Letterpress' }] }.merge(extra)
  end

  def follow_author
    create(:follow, :accepted, actor: owner, target_actor: author)
  end

  describe 'a failure in the middle' do
    it 'leaves nothing behind when the database stays locked, and enqueues no job' do
      allow(Poll).to receive(:create!).and_raise(lock_error)
      question = note('type' => 'Question', 'oneOf' => [{ 'name' => 'Tea' }, { 'name' => 'Coffee' }])

      expect { described_class.new(question, author, pushed: true).import! }.to raise_error(ActiveRecord::StatementInvalid)

      expect(ActivityPubObject.where(ap_id: note_id)).not_to exist
      expect([Mention.count, MediaAttachment.count, Notification.count, HomeFeedEntry.count]).to eq([0, 0, 0, 0])
      expect(RemoteMediaDownloadJob).not_to have_been_enqueued
    end

    it 'saves everything once the lock is gone' do
      follow_author
      calls = 0
      allow(Poll).to receive(:create!).and_wrap_original do |original, *args, **kwargs|
        calls += 1
        raise lock_error if calls == 1

        original.call(*args, **kwargs)
      end
      question = note('type' => 'Question', 'oneOf' => [{ 'name' => 'Tea' }, { 'name' => 'Coffee' }])

      object = described_class.new(question, author, pushed: true).import!

      expect(ActivityPubObject.where(ap_id: note_id).count).to eq(1)
      expect(object.poll.option_titles).to eq(%w[Tea Coffee])
      expect(object.media_attachments.count).to eq(1)
      expect(object.mentioned_actors).to eq([owner])
      expect(Notification.where(account: owner, notification_type: 'mention').count).to eq(1)
      expect(HomeFeedEntry.where(object_id: object.id.to_s)).to exist
      expect(RemoteMediaDownloadJob).to have_been_enqueued.exactly(:once)
    end
  end

  describe 'a part that cannot be saved' do
    it 'drops only an invalid poll, and still records the mention and adds the post to the home timeline' do
      follow_author
      question = note('type' => 'Question', 'oneOf' => [{ 'name' => 'Only one' }], 'endTime' => 'not a time')

      object = described_class.new(question, author, pushed: true).import!

      expect(object).to be_persisted
      expect(object.poll).to be_nil
      expect(object.mentioned_actors).to eq([owner])
      expect(Notification.where(account: owner, notification_type: 'mention').count).to eq(1)
      expect(HomeFeedEntry.where(object_id: object.id.to_s)).to exist
    end

    it 'drops only the attachments when they cannot be saved' do
      allow(MediaAttachment).to receive(:create!).and_raise(ArgumentError, 'broken attachment')

      object = described_class.new(note, author, pushed: true).import!

      expect(object.media_attachments).to be_empty
      expect(object.mentioned_actors).to eq([owner])
      expect(object.tags.pluck(:name)).to eq(['letterpress'])
    end

    it 'saves a direct message whose "to" is a single string, with its conversation' do
      dm = note('to' => owner.ap_id, 'attachment' => nil, 'tag' => [{ 'type' => 'Mention', 'href' => owner.ap_id }])

      object = described_class.new(dm, author, pushed: true).import!

      expect(object.visibility).to eq('direct')
      expect(object.reload.conversation).to be_present
    end
  end

  describe 'streaming' do
    it 'announces the post only after its attachments are saved' do
      attachments_at_publish = nil
      allow(StreamingEvent).to receive(:publish_status) { |object| attachments_at_publish = object.media_attachments.count }

      described_class.new(note, author, pushed: true).import!

      expect(attachments_at_publish).to eq(1)
    end
  end

  describe 'a fetched post (not pushed)' do
    let(:quoted) { create(:activity_pub_object, actor: owner) }

    it 'gets its hashtags, its quote, the reply count and a place in the home timeline, as a received post does' do
      follow_author
      parent = create(:activity_pub_object, actor: owner)
      data = note('quoteUrl' => quoted.ap_id, 'inReplyTo' => parent.ap_id, 'published' => 1.hour.ago.iso8601)

      object = nil
      expect { object = described_class.new(data, author).import! }
        .to have_enqueued_job(UpdateReplyCountJob).with(parent.ap_id)

      expect(object.tags.pluck(:name)).to eq(['letterpress'])
      expect(QuotePost.find_by(object: object, quoted_object: quoted)).to be_present
      expect(HomeFeedEntry.where(object_id: object.id.to_s)).to exist
      expect(Notification.where(account: owner, notification_type: 'quote').count).to eq(1)
    end

    it 'stays out of the home timeline and creates no notification when it is older than 12 hours' do
      follow_author
      data = note('quoteUrl' => quoted.ap_id, 'published' => 13.hours.ago.iso8601)

      object = described_class.new(data, author).import!

      expect(QuotePost.find_by(object: object, quoted_object: quoted)).to be_present
      expect(object.mentioned_actors).to eq([owner])
      expect(HomeFeedEntry.where(object_id: object.id.to_s)).not_to exist
      expect(Notification.where(account: owner)).to be_empty
    end

    it 'is treated as new when it was pushed, whatever its date' do
      follow_author
      object = described_class.new(note('published' => 2.days.ago.iso8601), author, pushed: true).import!

      expect(HomeFeedEntry.where(object_id: object.id.to_s)).to exist
      expect(Notification.where(account: owner, notification_type: 'mention').count).to eq(1)
    end
  end
end
