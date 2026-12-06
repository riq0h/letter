# frozen_string_literal: true

require 'rails_helper'

# フォローごとの設定をホームと通知に反映する(Mastodonの FeedManager#filter_from_home と FeedInsertWorker#notify? と同じ)
RSpec.describe HomeFeedManager do
  include ActiveJob::TestHelper

  let!(:user) { create(:actor, local: true) }
  let(:friend) { create(:actor, :remote) }
  let(:other_friend) { create(:actor, :remote) }
  let(:author) { create(:actor, :remote) }
  let!(:follow) { create(:follow, :accepted, actor: user, target_actor: friend) }

  def note(actor, **attrs)
    create(:activity_pub_object, :note, :remote, actor: actor, **attrs)
  end

  def entries
    HomeFeedEntry.order(:sort_id).pluck(:actor_id, :object_id, :reblog_id)
  end

  def home
    TimelineQuery.new(user, limit: 40).build_home_timeline
  end

  describe 'show_reblogs' do
    let(:boosted) { note(author) }
    let(:boost) { Reblog.create!(actor: friend, object: boosted) }

    it 'adds the boosts of an account by default' do
      described_class.add_reblog(boost)

      expect(entries).to eq([[friend.id, boosted.id.to_s, boost.id]])
    end

    context 'when the boosts of the account are hidden' do
      before { follow.update!(show_reblogs: false) }

      it 'does not add its boosts' do
        described_class.add_reblog(boost)

        expect(entries).to be_empty
      end

      it 'still adds its own statuses' do
        status = note(friend)

        described_class.add_status(status)

        expect(entries).to eq([[friend.id, status.id.to_s, nil]])
      end

      it 'still adds the boosts of other accounts' do
        create(:follow, :accepted, actor: user, target_actor: other_friend)
        other_boost = Reblog.create!(actor: other_friend, object: boosted)

        described_class.add_reblog(boost)
        described_class.add_reblog(other_boost)

        expect(entries).to eq([[other_friend.id, boosted.id.to_s, other_boost.id]])
      end

      it 'does not merge its boosts into the home feed' do
        described_class.add_status(note(user))
        status = note(friend)
        boost

        described_class.merge_actor(friend.id)

        expect(HomeFeedEntry.where(actor_id: friend.id).pluck(:object_id, :reblog_id)).to eq([[status.id.to_s, nil]])
      end

      it 'leaves its boosts out of the home timeline built from the posts' do
        boost
        status = note(friend)

        expect(described_class.populated?).to be(false)
        expect(home).to eq([status])
      end
    end

    context 'when the boosts are hidden after they were added' do
      before do
        create(:follow, :accepted, actor: user, target_actor: author)
        described_class.add_reblog(boost)
      end

      it 'removes them from the home feed and puts the boosted status back' do
        expect { follow.update!(show_reblogs: false) }.to have_enqueued_job(HideReblogsFromHomeFeedJob).with(friend.id)
        perform_enqueued_jobs(only: HideReblogsFromHomeFeedJob)

        expect(entries).to eq([[author.id, boosted.id.to_s, nil]])
      end

      it 'puts the later boost of another account back instead' do
        create(:follow, :accepted, actor: user, target_actor: other_friend)
        other_boost = Reblog.create!(actor: other_friend, object: boosted)

        follow.update!(show_reblogs: false)
        perform_enqueued_jobs(only: HideReblogsFromHomeFeedJob)

        expect(entries).to eq([[other_friend.id, boosted.id.to_s, other_boost.id]])
      end

      it 'keeps the boosts of an account whose boosts are shown' do
        described_class.remove_reblogs_by_actor(friend.id)

        expect(entries).to eq([[friend.id, boosted.id.to_s, boost.id]])
      end
    end

    it 'merges the recent boosts again when they are shown again' do
      follow.update!(show_reblogs: false)
      described_class.add_status(note(user))
      boost

      expect { follow.update!(show_reblogs: true) }.to have_enqueued_job(MergeHomeFeedJob).with(friend.id)
      perform_enqueued_jobs(only: MergeHomeFeedJob)

      expect(HomeFeedEntry.where(reblog_id: boost.id)).to exist
    end

    it 'does not touch the home feed when another option changes' do
      expect { follow.update!(notify: true) }.not_to have_enqueued_job
    end
  end

  describe 'languages' do
    before { follow.update!(languages: ['ja']) }

    it 'adds a status in a chosen language' do
      status = note(friend, language: 'ja')

      described_class.add_status(status)

      expect(entries).to eq([[friend.id, status.id.to_s, nil]])
    end

    it 'does not add a status in another language' do
      described_class.add_status(note(friend, language: 'en'))

      expect(entries).to be_empty
    end

    it 'adds a status of unknown language' do
      status = note(friend, language: nil)

      described_class.add_status(status)

      expect(entries.size).to eq(1)
    end

    it 'still adds a status in another language that has a followed tag' do
      tag = create(:tag)
      FollowedTag.create!(actor: user, tag: tag)
      status = note(friend, language: 'en')
      ObjectTag.create!(object: status, tag: tag)

      described_class.add_status(status)

      expect(entries.size).to eq(1)
    end

    it 'merges only the statuses in a chosen language' do
      described_class.add_status(note(user))
      japanese = note(friend, language: 'ja')
      note(friend, language: 'en')

      described_class.merge_actor(friend.id)

      expect(HomeFeedEntry.where(actor_id: friend.id).pluck(:object_id)).to eq([japanese.id.to_s])
    end

    it 'does not filter the statuses of an account followed without languages' do
      create(:follow, :accepted, actor: user, target_actor: other_friend)
      status = note(other_friend, language: 'en')

      described_class.add_status(status)

      expect(entries.size).to eq(1)
    end
  end

  describe 'notify' do
    def status_notifications
      Notification.where(account: user, notification_type: 'status')
    end

    it 'does not notify about new statuses by default' do
      described_class.add_status(note(friend))

      expect(status_notifications).to be_empty
    end

    context 'when the notifications about new statuses are enabled' do
      before { follow.update!(notify: true) }

      it 'notifies about a new status' do
        status = note(friend)

        described_class.add_status(status)

        expect(status_notifications.pluck(:from_account_id, :activity_type, :activity_id))
          .to eq([[friend.id, 'ActivityPubObject', status.id.to_s]])
      end

      it 'notifies only once when the status is delivered again' do
        status = note(friend)

        2.times { described_class.add_status(status) }

        expect(status_notifications.count).to eq(1)
      end

      it 'does not notify about a status that is put back without being new' do
        described_class.add_status(note(friend), publish: false)

        expect(status_notifications).to be_empty
      end

      it 'does not notify about boosts' do
        described_class.add_reblog(Reblog.create!(actor: friend, object: note(author)))

        expect(status_notifications).to be_empty
      end

      it 'does not notify about a reply to someone else' do
        create(:follow, :accepted, actor: user, target_actor: author)
        parent = note(author)

        described_class.add_status(note(friend, in_reply_to_ap_id: parent.ap_id))

        expect(status_notifications).to be_empty
      end

      it 'notifies about a reply to the own status' do
        parent = note(friend)
        described_class.add_status(parent)

        described_class.add_status(note(friend, in_reply_to_ap_id: parent.ap_id))

        expect(status_notifications.count).to eq(2)
      end

      it 'notifies about a direct status' do
        status = note(friend, visibility: 'direct')

        described_class.add_status(status)

        expect(status_notifications.pluck(:activity_id)).to eq([status.id.to_s])
      end

      it 'does not notify about a status in a language that is not chosen' do
        follow.update!(languages: ['ja'])

        described_class.add_status(note(friend, language: 'en'))

        expect(status_notifications).to be_empty
      end

      it 'does not notify about a status in a language that is not chosen, even when a followed tag puts it on the home feed' do
        follow.update!(languages: ['ja'])
        tag = create(:tag)
        FollowedTag.create!(actor: user, tag: tag)
        status = note(friend, language: 'en')
        ObjectTag.create!(object: status, tag: tag)

        described_class.add_status(status)

        expect(entries.size).to eq(1)
        expect(status_notifications).to be_empty
      end

      it 'does not notify about a muted account, even when its notifications are not muted' do
        create(:mute, actor: user, target_actor: friend, notifications: false)

        described_class.add_status(note(friend))

        expect(status_notifications).to be_empty
      end

      it 'does not notify about the statuses of other accounts' do
        create(:follow, :accepted, actor: user, target_actor: other_friend)

        described_class.add_status(note(other_friend))

        expect(status_notifications).to be_empty
      end
    end
  end
end
