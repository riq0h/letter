# frozen_string_literal: true

require 'rails_helper'

# 手元にある投稿のCreateは、Mastodonと同じく作り直さない。ピン留めとしてだけ取り込んでいた投稿は通常の投稿にし、
# フォローしている相手の投稿はホームに入れる。ロックで保存できなかったときは、送り直してもらえるように伝える
RSpec.describe CreateActivityOrganizer do
  include ActiveJob::TestHelper

  let!(:owner) { create(:actor, username: 'owner', local: true) }
  let(:sender) { create(:actor, :remote, domain: 'remote.example', ap_id: 'https://remote.example/users/alice') }
  let(:note_id) { 'https://remote.example/notes/1' }
  let(:note) do
    { 'id' => note_id, 'type' => 'Note', 'attributedTo' => sender.ap_id, 'content' => '<p>Pushed text</p>',
      'published' => Time.current.iso8601, 'to' => ['https://www.w3.org/ns/activitystreams#Public'] }
  end
  let(:activity) { { 'type' => 'Create', 'actor' => sender.ap_id, 'object' => note } }

  def existing(actor: sender, **attributes)
    create(:activity_pub_object, :remote, actor: actor, ap_id: note_id, content: '<p>Fetched text</p>', **attributes)
  end

  before { create(:follow, :accepted, actor: owner, target_actor: sender) }

  it 'turns a post that was taken in only as a pin into a normal post and adds it to the home timeline' do
    object = existing(is_pinned_only: true)
    allow(StreamingEvent).to receive(:publish_status)

    result = described_class.call(activity, sender)

    expect(result).to be_success
    expect(object.reload.is_pinned_only).to be false
    expect(HomeFeedEntry.where(object_id: object.id.to_s)).to exist
    expect(StreamingEvent).to have_received(:publish_status).with(object)
  end

  it 'adds an already fetched post to the home timeline without changing it' do
    object = existing(published_at: 2.days.ago)

    expect { described_class.call(activity, sender) }.not_to change(ActivityPubObject, :count)

    expect(object.reload.content).to include('Fetched text')
    expect(HomeFeedEntry.where(object_id: object.id.to_s).count).to eq(1)
  end

  it 'does not add the post twice when the Create is delivered again' do
    object = existing

    2.times { described_class.call(activity, sender) }

    expect(HomeFeedEntry.where(object_id: object.id.to_s).count).to eq(1)
  end

  it 'does nothing for a post that belongs to someone else' do
    other = create(:actor, :remote, domain: 'remote.example', ap_id: 'https://remote.example/users/bob')
    create(:follow, :accepted, actor: owner, target_actor: other)
    object = existing(actor: other, is_pinned_only: true)

    expect(described_class.call(activity, sender)).to be_success
    expect(object.reload.is_pinned_only).to be true
    expect(HomeFeedEntry.where(object_id: object.id.to_s)).not_to exist
  end

  describe 'a failure' do
    it 'is retryable when the database stayed locked, and nothing is saved' do
      allow(ObjectTag).to receive(:find_or_create_by)
        .and_raise(ActiveRecord::StatementInvalid.new('SQLite3::BusyException: database is locked'))
      activity['object']['tag'] = [{ 'type' => 'Hashtag', 'name' => '#Letterpress' }]

      result = described_class.call(activity, sender)

      expect(result).to be_failure
      expect(result).to be_retryable
      expect(ActivityPubObject.where(ap_id: note_id)).not_to exist
    end

    it 'is not retryable when the post itself cannot be saved' do
      allow(ActivityPubObject).to receive(:create!).and_raise(ActiveRecord::RecordInvalid.new(ActivityPubObject.new))

      result = described_class.call(activity, sender)

      expect(result).to be_failure
      expect(result).not_to be_retryable
    end

    it 'counts as done when the same post was saved at the same moment' do
      allow(ActivityPubObject).to receive(:find_by).and_call_original
      allow(ActivityPubObject).to receive(:find_by).with(ap_id: note_id).and_return(nil)
      existing

      result = described_class.call(activity, sender)

      expect(result).to be_success
      expect(ActivityPubObject.where(ap_id: note_id).count).to eq(1)
    end
  end
end
