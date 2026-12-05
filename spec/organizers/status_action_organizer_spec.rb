# frozen_string_literal: true

require 'rails_helper'

RSpec.describe StatusActionOrganizer do
  let(:actor) { create(:actor, local: true) }
  let(:status_actor) { create(:actor, :remote) }
  let(:status) { create(:activity_pub_object, actor: status_actor) }

  before do
    # トランザクションテストではafter_commitが発火しないため、
    # enqueue_send_activityをバイパスして直接perform_laterを呼ぶ
    allow_any_instance_of(described_class).to receive(:enqueue_send_activity) do |_obj, activity, inbox_urls|
      SendActivityJob.perform_later(activity.id, inbox_urls) if inbox_urls.present?
    end
  end

  describe '.call' do
    context 'with like action' do
      it 'creates like activity successfully' do
        result = described_class.call(actor, action_type: 'like', status: status)

        expect(result).to be_success
        expect(result.activity).to be_a(Activity)
        expect(result.activity.activity_type).to eq('Like')
        expect(result.activity.actor).to eq(actor)
        expect(result.activity.target_ap_id).to eq(status.ap_id)
      end

      it 'queues activity delivery' do
        expect(SendActivityJob).to receive(:perform_later)

        described_class.call(actor, action_type: 'like', status: status)
      end
    end

    context 'with undo_like action' do
      let!(:like_activity) do
        create(:activity,
               activity_type: 'Like',
               actor: actor,
               target_ap_id: status.ap_id)
      end

      it 'creates undo like activity successfully' do
        result = described_class.call(actor, action_type: 'undo_like', status: status)

        expect(result).to be_success
        expect(result.activity).to be_a(Activity)
        expect(result.activity.activity_type).to eq('Undo')
        expect(result.activity.target_ap_id).to eq(like_activity.ap_id)
      end

      it 'deletes original like activity' do
        expect { described_class.call(actor, action_type: 'undo_like', status: status) }
          .to change { Activity.where(id: like_activity.id).count }.by(-1)
      end

      it 'sends no Undo when no Like was recorded, and still succeeds' do
        like_activity.destroy

        result = nil
        expect { result = described_class.call(actor, action_type: 'undo_like', status: status) }
          .not_to(change { Activity.where(activity_type: 'Undo').count })

        expect(result).to be_success
        expect(result.activity).to be_nil
      end
    end

    context 'with announce action' do
      it 'creates announce activity successfully' do
        result = described_class.call(actor, action_type: 'announce', status: status)

        expect(result).to be_success
        expect(result.activity).to be_a(Activity)
        expect(result.activity.activity_type).to eq('Announce')
        expect(result.activity.actor).to eq(actor)
        expect(result.activity.target_ap_id).to eq(status.ap_id)
      end

      it 'queues activity delivery' do
        expect(SendActivityJob).to receive(:perform_later)

        described_class.call(actor, action_type: 'announce', status: status)
      end
    end

    context 'with undo_announce action' do
      let!(:announce_activity) do
        create(:activity,
               activity_type: 'Announce',
               actor: actor,
               target_ap_id: status.ap_id)
      end

      it 'creates undo announce activity successfully' do
        result = described_class.call(actor, action_type: 'undo_announce', status: status)

        expect(result).to be_success
        expect(result.activity).to be_a(Activity)
        expect(result.activity.activity_type).to eq('Undo')
        expect(result.activity.target_ap_id).to eq(announce_activity.ap_id)
      end

      it 'deletes original announce activity' do
        expect { described_class.call(actor, action_type: 'undo_announce', status: status) }
          .to change { Activity.where(id: announce_activity.id).count }.by(-1)
      end

      it 'sends no Undo when no Announce was recorded, and still succeeds' do
        announce_activity.destroy

        result = nil
        expect { result = described_class.call(actor, action_type: 'undo_announce', status: status) }
          .not_to(change { Activity.where(activity_type: 'Undo').count })

        expect(result).to be_success
        expect(result.activity).to be_nil
      end
    end

    # ブーストとその取り消しは、フォロワーにも届ける(Mastodonと同じ)
    describe 'delivery of boosts to followers' do
      let(:follower_inbox) { 'https://followers.example/inbox' }
      let(:follower) do
        create(:actor, :remote, domain: 'followers.example', inbox_url: 'https://followers.example/users/mio/inbox',
                                shared_inbox_url: follower_inbox)
      end
      let(:deliveries) { [] }

      before do
        create(:follow, :accepted, actor: follower, target_actor: actor)
        allow(SendActivityJob).to receive(:perform_later) { |activity_id, inboxes| deliveries << [activity_id, inboxes] }
      end

      def delivered_inboxes(action_type, target)
        deliveries.clear
        result = described_class.call(actor, action_type: action_type, status: target)
        expect(result).to be_success
        deliveries.select { |activity_id, _| activity_id == result.activity.id }.flat_map(&:last)
      end

      def sent_data(activity)
        SendActivityJob.new.send(:build_activity_data, activity)
      end

      %w[public unlisted].each do |visibility|
        it "delivers a boost of a #{visibility} post and its undo to the author and the followers" do
          target = create(:activity_pub_object, actor: status_actor, visibility: visibility)

          expect(delivered_inboxes('announce', target)).to contain_exactly(status_actor.inbox_url, follower_inbox)
          expect(delivered_inboxes('undo_announce', target)).to contain_exactly(status_actor.inbox_url, follower_inbox)
        end
      end

      it 'delivers a boost of our own post and its undo to the followers' do
        target = create(:activity_pub_object, actor: actor, visibility: 'unlisted')

        expect(delivered_inboxes('announce', target)).to eq([follower_inbox])
        expect(delivered_inboxes('undo_announce', target)).to eq([follower_inbox])
      end

      it 'keeps a boost of our own followers-only post addressed to the followers only' do
        target = create(:activity_pub_object, actor: actor, visibility: 'private')

        expect(delivered_inboxes('announce', target)).to eq([follower_inbox])
        announce = sent_data(Activity.find_by!(activity_type: 'Announce', target_ap_id: target.ap_id))
        expect(announce['to']).to eq([actor.followers_url])
        expect(announce['cc']).to eq([actor.ap_id])

        expect(delivered_inboxes('undo_announce', target)).to eq([follower_inbox])
        undo = sent_data(Activity.where(activity_type: 'Undo', actor: actor).sole)
        expect(undo['to']).to eq([actor.followers_url])
        expect(undo['object']).to include('type' => 'Announce', 'to' => [actor.followers_url])
      end

      it 'addresses a boost of a public post to Public and the followers' do
        described_class.call(actor, action_type: 'announce', status: status)

        announce = sent_data(Activity.find_by!(activity_type: 'Announce', target_ap_id: status.ap_id))
        expect(announce['to']).to eq(['https://www.w3.org/ns/activitystreams#Public'])
        expect(announce['cc']).to contain_exactly(actor.followers_url, status_actor.ap_id)
      end

      it 'does not deliver likes or their undo to the followers' do
        expect(delivered_inboxes('like', status)).to eq([status_actor.inbox_url])
        expect(delivered_inboxes('undo_like', status)).to eq([status_actor.inbox_url])
      end
    end

    context 'with unsupported action type' do
      it 'returns failure' do
        result = described_class.call(actor, action_type: 'unknown', status: status)

        expect(result).to be_failure
        expect(result.error).to include('Unsupported action type')
      end
    end
  end

  describe '#call' do
    subject(:organizer) { described_class.new(actor, action_type: 'like', status: status) }

    it 'handles errors gracefully' do
      # ActivityPubObjectのコールバックを無効化してからActivityモデルにエラーを設定
      allow_any_instance_of(ActivityPubObject).to receive(:create_activity_if_needed)
      allow(Activity).to receive(:create!).and_raise(StandardError, 'Database error')

      result = organizer.call

      expect(result).to be_failure
      expect(result.error).to eq('Database error')
    end

    context 'when status actor has no inbox_url' do
      it 'does not queue delivery job' do
        # inbox_urlを空にする
        status.actor.update_column(:inbox_url, '')

        expect(SendActivityJob).not_to receive(:perform_later)

        described_class.call(actor, action_type: 'like', status: status)
      end
    end
  end

  describe 'Result class' do
    describe '#success?' do
      it 'returns true for successful result' do
        result = described_class::Result.new(success: true)
        expect(result).to be_success
      end

      it 'returns false for failed result' do
        result = described_class::Result.new(success: false)
        expect(result).not_to be_success
      end
    end

    describe '#failure?' do
      it 'returns false for successful result' do
        result = described_class::Result.new(success: true)
        expect(result).not_to be_failure
      end

      it 'returns true for failed result' do
        result = described_class::Result.new(success: false)
        expect(result).to be_failure
      end
    end

    describe 'immutability' do
      it 'is immutable' do
        result = described_class::Result.new(success: true)
        expect(result).to be_frozen
      end
    end
  end

  describe 'activity creation' do
    it 'generates unique AP IDs' do
      result1 = described_class.call(actor, action_type: 'like', status: status)
      result2 = described_class.call(actor, action_type: 'announce', status: status)

      expect(result1.activity.ap_id).not_to eq(result2.activity.ap_id)
      expect(result1.activity.ap_id).to include(Rails.application.config.activitypub.base_url)
      expect(result2.activity.ap_id).to include(Rails.application.config.activitypub.base_url)
    end

    it 'sets correct timestamps' do
      result = described_class.call(actor, action_type: 'like', status: status)

      expect(result.activity.published_at).to be_within(1.second).of(Time.current)
    end

    it 'sets local flag correctly' do
      result = described_class.call(actor, action_type: 'like', status: status)

      expect(result.activity.local).to be(true)
    end
  end
end
