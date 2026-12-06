# frozen_string_literal: true

require 'rails_helper'

# 保持期間を過ぎた他サーバの投稿のうち、こちらの操作と関係の無いものだけを消す
RSpec.describe RemoteStatusPurger do
  let(:owner) { create(:actor, local: true) }
  let(:stranger) { create(:actor, :remote) }
  let(:cutoff) { 180.days.ago }

  def purge
    described_class.new(cutoff).purge
  end

  # 保存した時刻とIDの時刻をそろえた、他サーバの投稿
  def remote_status(age: 200.days, actor: stranger, **attributes)
    time = age.ago
    create(:activity_pub_object, :remote, actor: actor, id: Letter::Snowflake.generate_at(time),
                                          published_at: time, created_at: time, **attributes)
  end

  def local_status(**attributes)
    create(:activity_pub_object, actor: owner, local: true, **attributes)
  end

  def mention(status, actor)
    Mention.create!(object: status, actor: actor, ap_id: "#{status.ap_id}#mention-#{actor.id}", skip_notification: true)
  end

  def schedule_reply_to(status)
    create(:scheduled_status, actor: owner, params: { 'status' => 'Later', 'in_reply_to_id' => status.id.to_s })
  end

  def kept?(status)
    ActivityPubObject.exists?(status.id)
  end

  before { owner }

  describe 'statuses that nothing here refers to' do
    it 'removes an old status of an account nobody here follows' do
      status = remote_status

      expect(purge).to eq(1)
      expect(kept?(status)).to be false
    end

    it 'removes what belongs to the status' do
      status = remote_status
      other = create(:actor, :remote)
      create(:favourite, actor: other, object: status)
      create(:reblog, actor: other, object: status, created_at: 190.days.ago)
      create(:object_tag, object: status)
      mention(status, other)
      create(:media_attachment, object: status, actor: stranger)
      create(:activity, actor: stranger, activity_type: 'Create', object_ap_id: status.ap_id, local: false)

      purge

      expect(kept?(status)).to be false
      expect(Favourite.where(object_id: status.id)).to be_empty
      expect(Reblog.where(object_id: status.id)).to be_empty
      expect(ObjectTag.where(object_id: status.id)).to be_empty
      expect(Mention.where(object_id: status.id)).to be_empty
      expect(MediaAttachment.where(object_id: status.id)).to be_empty
      expect(Activity.where(object_ap_id: status.ap_id)).to be_empty
    end

    it 'keeps the counters that describe the other server' do
      parent = remote_status(age: 10.days)
      remote_status(in_reply_to_ap_id: parent.ap_id)
      stranger.update_columns(posts_count: 10)
      parent.update_columns(replies_count: 3)

      expect(purge).to eq(1)
      expect(stranger.reload.posts_count).to eq(10)
      expect(parent.reload.replies_count).to eq(3)
    end

    it 'does not announce the removal to streaming clients, unlike a deletion that arrived from the other server' do
      allow(Streaming::Listeners).to receive_messages(listening?: true, timelines_listening?: true)
      remote_status
      deleted = remote_status(age: 10.days)

      expect { purge }.not_to change(StreamingEvent, :count)
      expect { deleted.destroy! }.to change(StreamingEvent.where(kind: 'delete'), :count).by(1)
    end
  end

  describe 'statuses that are kept' do
    it 'keeps a status that is newer than the retention period' do
      status = remote_status(age: 100.days)

      expect(purge).to eq(0)
      expect(kept?(status)).to be true
    end

    it 'keeps an old status that was stored recently' do
      time = 200.days.ago
      status = create(:activity_pub_object, :remote, actor: stranger, id: Letter::Snowflake.generate_at(time),
                                                     published_at: time, created_at: 1.day.ago)

      purge

      expect(kept?(status)).to be true
    end

    it 'keeps local statuses' do
      time = 200.days.ago
      status = local_status(id: Letter::Snowflake.generate_at(time), published_at: time, created_at: time)

      purge

      expect(kept?(status)).to be true
    end

    it 'keeps statuses of followed accounts' do
      followed = create(:actor, :remote)
      create(:follow, actor: owner, target_actor: followed, accepted: true)
      status = remote_status(actor: followed)

      purge

      expect(kept?(status)).to be true
    end

    it 'keeps direct messages, votes and statuses imported for a pinned list' do
      statuses = [remote_status(visibility: 'direct'), remote_status(object_type: 'Vote'), remote_status(is_pinned_only: true)]

      purge

      expect(statuses.map { |status| kept?(status) }).to all(be true)
    end

    it 'keeps what a local account favourited, bookmarked, boosted or filtered' do
      favourited = remote_status
      bookmarked = remote_status
      boosted = remote_status
      filtered = remote_status
      create(:favourite, actor: owner, object: favourited)
      create(:bookmark, actor: owner, object: bookmarked)
      create(:reblog, actor: owner, object: boosted)
      filter = Filter.create!(actor: owner, title: 'Hidden', context: ['home'], filter_action: 'hide')
      FilterStatus.create!(filter: filter, status: filtered)

      expect(purge).to eq(0)
      expect([favourited, bookmarked, boosted, filtered].map { |status| kept?(status) }).to all(be true)
    end

    it 'keeps a poll a local account voted in' do
      status = remote_status(object_type: 'Question')
      poll = create(:poll, object: status)
      PollVote.create!(poll: poll, actor: owner, choice: 0)

      purge

      expect(kept?(status)).to be true
    end

    it 'keeps a pinned status and a status that was boosted within the retention period' do
      pinned = remote_status
      boosted = remote_status
      PinnedStatus.create!(actor: stranger, object: pinned)
      create(:reblog, actor: create(:actor, :remote), object: boosted, created_at: 3.days.ago)

      purge

      expect([pinned, boosted].map { |status| kept?(status) }).to all(be true)
    end

    it 'keeps a status that mentions a local account or that a notification points to' do
      mentioning = remote_status
      notified = remote_status
      mention(mentioning, owner)
      create(:notification, account: owner, from_account: stranger, notification_type: 'status',
                            activity_type: 'ActivityPubObject', activity_id: notified.id)

      purge

      expect([mentioning, notified].map { |status| kept?(status) }).to all(be true)
    end

    it 'keeps the statuses of a conversation a local account posted in' do
      conversation = 'https://remote.example.com/contexts/1'
      first = remote_status(conversation_ap_id: conversation)
      second = remote_status(conversation_ap_id: conversation, in_reply_to_ap_id: first.ap_id)
      local_status(conversation_ap_id: conversation, in_reply_to_ap_id: second.ap_id)
      sibling = remote_status(conversation_ap_id: conversation, in_reply_to_ap_id: first.ap_id)

      expect(purge).to eq(0)
      expect([first, second, sibling].map { |status| kept?(status) }).to all(be true)
    end

    it 'keeps the status a local status replies to and the replies to a local status' do
      parent = remote_status(conversation_ap_id: 'https://remote.example.com/contexts/2')
      mine = local_status(in_reply_to_ap_id: parent.ap_id, conversation_ap_id: 'https://test.localhost/contexts/3')
      reply = remote_status(in_reply_to_ap_id: mine.ap_id, conversation_ap_id: 'https://remote.example.com/contexts/4')

      expect(purge).to eq(0)
      expect([parent, reply].map { |status| kept?(status) }).to all(be true)
    end

    it 'keeps statuses linked to a local status by a quote' do
      quoted = remote_status
      quoting = remote_status
      create(:quote_post, object: local_status, quoted_object: quoted, actor: owner)
      create(:quote_post, object: quoting, quoted_object: local_status, actor: stranger)

      expect(purge).to eq(0)
      expect([quoted, quoting].map { |status| kept?(status) }).to all(be true)
    end

    it 'keeps the statuses a scheduled status replies to or quotes' do
      reply_target = remote_status
      quoted = remote_status(age: 210.days)
      numeric_target = remote_status(age: 220.days)
      create(:scheduled_status, actor: owner, params: { 'status' => 'Later', 'in_reply_to_id' => reply_target.id.to_s })
      create(:scheduled_status, actor: owner, params: { 'status' => 'Later', 'quoted_status_id' => quoted.id.to_s })
      create(:scheduled_status, actor: owner, params: { 'status' => 'Later', 'in_reply_to_id' => numeric_target.id.to_i })

      expect(purge).to eq(0)
      expect([reply_target, quoted, numeric_target].map { |status| kept?(status) }).to all(be true)
    end

    it 'removes the status once the scheduled status that referred to it is gone' do
      status = remote_status
      scheduled = create(:scheduled_status, actor: owner, params: { 'status' => 'Later', 'in_reply_to_id' => status.id.to_s })
      purge
      scheduled.destroy!

      expect(purge).to eq(1)
      expect(kept?(status)).to be false
    end

    it 'removes a reply first and the status it replies to on a later run' do
      parent = remote_status(age: 210.days)
      reply = remote_status(in_reply_to_ap_id: parent.ap_id)

      expect(purge).to eq(1)
      expect(kept?(parent)).to be true
      expect(kept?(reply)).to be false

      expect(purge).to eq(1)
      expect(kept?(parent)).to be false
    end

    it 'keeps the ancestors and the quoted status of a status that is kept' do
      parent = remote_status(age: 210.days)
      quoted = remote_status(age: 210.days)
      favourited = remote_status(in_reply_to_ap_id: parent.ap_id)
      create(:quote_post, object: favourited, quoted_object: quoted, actor: stranger)
      create(:favourite, actor: owner, object: favourited)

      2.times { purge }

      expect([parent, quoted, favourited].map { |status| kept?(status) }).to all(be true)
    end
  end

  describe 'limits of one run' do
    it 'removes at most the configured number of statuses' do
      stub_const('RemoteStatusPurger::PURGE_LIMIT', 3)
      stub_const('RemoteStatusPurger::BATCH_SIZE', 2)
      Array.new(5) { |i| remote_status(age: (200 + i).days) }

      expect(purge).to eq(3)
      expect(ActivityPubObject.where(local: false).count).to eq(2)
    end

    it 'keeps a status a local account reacted to after the batch was checked' do
      first = remote_status(age: 210.days)
      second = remote_status
      allow(ActivityPubObject).to receive(:find_by).and_wrap_original do |original, *args, **options|
        create(:favourite, actor: owner, object: second) if options[:id] == second.id
        original.call(*args, **options)
      end

      expect(purge).to eq(1)
      expect(kept?(first)).to be false
      expect(kept?(second)).to be true
      expect(Favourite.where(object_id: second.id, actor_id: owner.id)).to exist
    end

    it 'keeps a status a reply was scheduled to after the batch was checked' do
      first = remote_status(age: 210.days)
      second = remote_status
      allow(ActivityPubObject).to receive(:find_by).and_wrap_original do |original, *args, **options|
        schedule_reply_to(second) if options[:id] == second.id
        original.call(*args, **options)
      end

      expect(purge).to eq(1)
      expect(kept?(first)).to be false
      expect(kept?(second)).to be true
    end

    it 'continues from where the previous run stopped' do
      stub_const('RemoteStatusPurger::SCAN_LIMIT', 2)
      stub_const('RemoteStatusPurger::BATCH_SIZE', 2)
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
      followed = create(:actor, :remote)
      create(:follow, actor: owner, target_actor: followed, accepted: true)
      2.times { |i| remote_status(age: (220 + i).days, actor: followed) }
      status = remote_status

      expect(purge).to eq(0)
      expect(purge).to eq(1)
      expect(kept?(status)).to be false
    end
  end
end
