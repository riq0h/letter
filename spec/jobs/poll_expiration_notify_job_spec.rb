# frozen_string_literal: true

require 'rails_helper'

RSpec.describe PollExpirationNotifyJob, type: :job do
  before do
    allow(Rails.logger).to receive(:info)
    allow(Rails.logger).to receive(:warn)
    allow(Rails.logger).to receive(:error)
    allow(Rails.logger).to receive(:debug)
  end

  describe '#perform' do
    context 'with expired local poll' do
      let(:local_user) { create(:actor, local: true, username: 'testuser') }
      let(:status) { create(:activity_pub_object, actor: local_user, object_type: 'Note') }
      let(:poll) do
        poll = build(:poll, object: status)
        poll.expires_at = 1.hour.ago
        poll.save!(validate: false)
        poll
      end

      before do
        # 手動で投票を作成
        vote = poll.poll_votes.build(actor: local_user, choice: 0)
        vote.save!(validate: false)
        poll.reload
      end

      it 'processes expired poll and creates notification for voter' do
        expect do
          described_class.new.perform(poll.id)
        end.to change(Notification, :count).by(1)

        notification = Notification.last
        expect(notification.notification_type).to eq('poll')
        expect(notification.account).to eq(local_user)
      end

      it 'recalculates vote counts for local poll' do
        expect(poll.poll_votes.count).to eq(1)

        described_class.new.perform(poll.id)
        poll.reload

        expect(poll.votes_count).to eq(1)
        expect(poll.voters_count).to eq(1)
      end

      it 'does not create duplicate notifications' do
        # 初回実行
        described_class.new.perform(poll.id)

        expect do
          # 2回目実行（重複チェック）
          described_class.new.perform(poll.id)
        end.not_to change(Notification, :count)
      end
    end

    context 'with expired local poll and multiple voters' do
      let(:poll_creator) { create(:actor, local: true, username: 'testuser1') }
      let(:other_voter) { create(:actor, local: true, username: 'testuser2') }
      let(:status) { create(:activity_pub_object, actor: poll_creator, object_type: 'Note') }
      let(:poll) do
        poll = build(:poll, object: status)
        poll.expires_at = 1.hour.ago
        poll.save!(validate: false)
        poll
      end

      before do
        # 作成者が投票
        vote1 = poll.poll_votes.build(actor: poll_creator, choice: 0)
        vote1.save!(validate: false)

        # 別のユーザが投票
        vote2 = poll.poll_votes.build(actor: other_voter, choice: 1)
        vote2.save!(validate: false)
        poll.reload
      end

      it 'creates notifications for both voters' do
        expect do
          described_class.new.perform(poll.id)
        end.to change(Notification, :count).by(2)

        notifications = Notification.where(notification_type: 'poll').order(:id)
        expect(notifications.pluck(:account_id)).to contain_exactly(poll_creator.id, other_voter.id)
      end
    end

    context 'with expired local poll and non-voting creator' do
      let(:creator) { create(:actor, local: true, username: 'creator') }
      let(:voter) { create(:actor, local: true, username: 'voter') }
      let(:status) { create(:activity_pub_object, actor: creator, object_type: 'Note') }
      let(:poll) do
        poll = build(:poll, object: status)
        poll.expires_at = 1.hour.ago
        poll.save!(validate: false)
        poll
      end

      before do
        # 作成者以外が投票
        vote = poll.poll_votes.build(actor: voter, choice: 0)
        vote.save!(validate: false)
        poll.reload
      end

      it 'creates notifications for voter and creator' do
        expect do
          described_class.new.perform(poll.id)
        end.to change(Notification, :count).by(2)

        notifications = Notification.where(notification_type: 'poll')
        expect(notifications.pluck(:account_id)).to contain_exactly(creator.id, voter.id)
      end
    end

    context 'with expired remote poll' do
      let(:remote_user) { create(:actor, :remote, username: 'remoteuser') }
      let(:local_user) { create(:actor, local: true, username: 'localuser') }
      let(:remote_status) { create(:activity_pub_object, actor: remote_user, object_type: 'Note') }
      let(:remote_poll) do
        poll = build(:poll, object: remote_status)
        poll.expires_at = 1.hour.ago
        poll.save!(validate: false)
        poll
      end

      before do
        # ローカルユーザが外部pollに投票
        vote = remote_poll.poll_votes.build(actor: local_user, choice: 0)
        vote.save!(validate: false)
        remote_poll.reload
      end

      it 'notifies local users who voted on remote poll' do
        expect do
          described_class.new.perform(remote_poll.id)
        end.to change(Notification, :count).by(1)

        notification = Notification.last
        expect(notification.notification_type).to eq('poll')
        expect(notification.account).to eq(local_user)
        expect(notification.from_account).to eq(remote_user)
      end
    end

    context 'with non-expired poll' do
      let(:local_user) { create(:actor, local: true, username: 'testuser') }
      let(:status) { create(:activity_pub_object, actor: local_user, object_type: 'Note') }
      let(:active_poll) do
        create(:poll,
               object: status,
               expires_at: 1.hour.from_now)
      end

      before do
        vote = active_poll.poll_votes.build(actor: local_user, choice: 0)
        vote.save!(validate: false)
      end

      it 'does not process active poll and reschedules' do
        expect do
          expect { described_class.new.perform(active_poll.id) }
            .to have_enqueued_job(described_class).with(active_poll.id).at(active_poll.expires_at + 5.minutes)
        end.not_to change(Notification, :count)
      end
    end

    context 'with missing poll' do
      it 'handles RecordNotFound gracefully' do
        expect do
          described_class.new.perform(99_999)
        end.not_to raise_error

        expect(Rails.logger).to have_received(:warn)
          .with(match(/Poll 99999 not found/))
      end
    end
  end

  # 締め切った後の票数は、元のサーバがその投稿の id で返した、作者本人の文書からだけ取る
  describe 'the final tally of a poll of another server' do
    let(:remote_user) { create(:actor, :remote, username: 'remoteuser') }
    let(:local_user) { create(:actor, local: true, username: 'localuser') }
    let(:remote_status) { create(:activity_pub_object, :remote, actor: remote_user, object_type: 'Question') }
    let(:remote_poll) { create(:poll, :remote_expired, object: remote_status) }
    let(:client) { ActivityPubHttpClient.new }

    before do
      allow(ActivityPubHttpClient).to receive(:new).and_return(client)
      allow(client).to receive(:validate_url_for_ssrf!).and_return(true)
    end

    def question(overrides = {})
      { 'id' => remote_status.ap_id, 'type' => 'Question', 'attributedTo' => remote_user.ap_id, 'votersCount' => 8,
        'oneOf' => [{ 'name' => 'Option 1', 'replies' => { 'totalItems' => 5 } },
                    { 'name' => 'Option 2', 'replies' => { 'totalItems' => 3 } }] }.merge(overrides)
    end

    def answer(url, document)
      response = instance_double(OutboundHttp::Response, code: 200, success?: true, body: document.to_json,
                                                         headers: { 'content-type' => 'application/activity+json' })
      allow(OutboundHttp).to receive(:get).with(url, anything).and_return(response)
    end

    def tally
      remote_poll.reload
      [remote_poll.options.pluck('votes_count'), remote_poll.votes_count, remote_poll.voters_count]
    end

    it 'takes the tally from the document of the post served by its author' do
      answer(remote_status.ap_id, question)

      described_class.new.perform(remote_poll.id)

      expect(tally).to eq([[5, 3], 8, 8])
    end

    # 投稿のURLが別の文書へ転送されたり、別の投稿・別の作者の文書や Tombstone を返したりしても、票数を書き換えない
    it 'leaves the tally when the URL redirects to a document on another server that claims the id of the post' do
      redirect = instance_double(OutboundHttp::Response, code: 302, success?: false, body: '',
                                                         headers: { 'location' => 'https://elsewhere.example/doc' })
      allow(OutboundHttp).to receive(:get).with(remote_status.ap_id, anything).and_return(redirect)
      answer('https://elsewhere.example/doc', question)

      expect { described_class.new.perform(remote_poll.id) }.not_to(change { tally })
    end

    it 'leaves the tally when the document is another post' do
      other_post = 'https://remote.example.com/users/remoteuser/posts/other'
      answer(other_post, question('id' => other_post))
      answer(remote_status.ap_id, question('id' => other_post))

      expect { described_class.new.perform(remote_poll.id) }.not_to(change { tally })
    end

    it 'leaves the tally when the document is by someone else' do
      answer(remote_status.ap_id, question('attributedTo' => 'https://remote.example.com/users/someone-else'))

      expect { described_class.new.perform(remote_poll.id) }.not_to(change { tally })
    end

    it 'leaves the tally when the document is a Tombstone' do
      answer(remote_status.ap_id, question('type' => 'Tombstone'))

      expect { described_class.new.perform(remote_poll.id) }.not_to(change { tally })
    end

    # フォロワー限定の投票は、署名の無い取得には 404 が返る。投票したアカウントの鍵で最初から署名して取る
    it 'signs the request as the local voter, so that a followers-only poll answers' do
      create(:actor, local: true, username: 'bystander')
      remote_poll.poll_votes.build(actor: local_user, choice: 0).save!(validate: false)
      not_found = instance_double(OutboundHttp::Response, code: 404, success?: false, body: '', headers: {})
      document = instance_double(OutboundHttp::Response, code: 200, success?: true, body: question.to_json,
                                                         headers: { 'content-type' => 'application/activity+json' })
      allow(OutboundHttp).to receive(:get) do |_url, **options|
        options[:headers]['Signature'].to_s.include?(%(keyId="#{local_user.ap_id}#main-key")) ? document : not_found
      end

      described_class.new.perform(remote_poll.id)

      expect(tally).to eq([[5, 3], 8, 8])
    end

    it 'still notifies the voter when the origin does not answer' do
      remote_poll.poll_votes.build(actor: local_user, choice: 0).save!(validate: false)
      allow(OutboundHttp).to receive(:get).and_raise(Net::OpenTimeout)

      expect { described_class.new.perform(remote_poll.id) }.to change(Notification, :count).by(1)
    end
  end
end
