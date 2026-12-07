# frozen_string_literal: true

require 'rails_helper'

# 1人の相手へ送る活動(フォローとその承認、ブロックとその解除)も、相手のサーバが応答しないときは、
# ほかの配送と同じ間隔と回数(RedeliverActivityJob)で送り直す。受け取らないという答えでは送り直さない
RSpec.describe 'Delivery of an activity to a single inbox', type: :job do
  let(:me) { create(:actor, local: true) }
  let(:remote) do
    create(:actor, :remote, domain: 'far.example', ap_id: 'https://far.example/users/bob',
                            inbox_url: 'https://far.example/users/bob/inbox', shared_inbox_url: nil)
  end
  let(:inbox) { 'https://far.example/users/bob/inbox' }
  let(:sender) { instance_double(ActivitySender) }
  let(:no_answer) { { success: false, error: 'Timeout: execution expired' } }
  let(:server_error) { { success: false, code: 503, error: '503 - unavailable' } }
  let(:gone) { { success: false, code: 410, error: '410 - gone' } }

  before do
    allow(ActivitySender).to receive(:new).and_return(sender)
    allow_any_instance_of(ActorFetcher).to receive(:refresh).and_return(nil)
  end

  def remote_answers(result)
    allow(sender).to receive(:send_activity).and_return(result)
  end

  # ブロックの中で積まれたジョブのクラス名(記録を作ったときに積まれたジョブは数えない)
  def jobs_enqueued
    ActiveJob::Base.queue_adapter.enqueued_jobs.clear
    yield
    ActiveJob::Base.queue_adapter.enqueued_jobs.pluck('job_class')
  end

  def stopped_server
    create(:unavailable_server, domain: 'far.example', first_error_at: 30.days.ago, last_error_at: 1.hour.ago)
  end

  describe SendAcceptJob do
    let!(:follow) { create(:follow, actor: remote, target_actor: me, accepted: true) }

    it 'delivers the Accept again later when the server of the follower does not answer' do
      remote_answers(no_answer)

      expect { described_class.perform_now(follow) }
        .to have_enqueued_job(RedeliverActivityJob)
        .with(hash_including('type' => 'Accept', 'object' => hash_including('id' => follow.follow_activity_ap_id)), inbox, me.id, 1)
      expect(UnavailableServer.find_by(domain: 'far.example')).to be_present
    end

    it 'leaves the later deliveries to the redelivery job alone' do
      remote_answers(no_answer)

      expect(jobs_enqueued { described_class.perform_now(follow) }).to eq(['RedeliverActivityJob'])
    end

    it 'does not deliver again when the server refuses the Accept' do
      remote_answers(gone)

      expect(jobs_enqueued { described_class.perform_now(follow) }).to be_empty
    end

    it 'does not send to a server that delivery has been stopped for' do
      stopped_server
      allow(sender).to receive(:send_activity)

      described_class.perform_now(follow)

      expect(sender).not_to have_received(:send_activity)
    end
  end

  describe SendFollowJob do
    let!(:follow) { create(:follow, actor: me, target_actor: remote, accepted: false) }

    it 'keeps the follow request and delivers it again later when the server does not answer' do
      remote_answers(server_error)

      expect { described_class.perform_now(follow) }
        .to have_enqueued_job(RedeliverActivityJob)
        .with(hash_including('type' => 'Follow', 'id' => follow.follow_activity_ap_id), inbox, me.id, 1, bypass_availability: true)
      expect(Follow.exists?(follow.id)).to be(true)
    end

    it 'leaves the later deliveries to the redelivery job alone' do
      remote_answers(server_error)

      expect(jobs_enqueued { described_class.perform_now(follow) }).to eq(['RedeliverActivityJob'])
    end

    it 'removes the follow request when the server refuses it' do
      remote_answers(gone)

      expect(jobs_enqueued { described_class.perform_now(follow) }).not_to include('RedeliverActivityJob', 'SendFollowJob')
      expect(Follow.exists?(follow.id)).to be(false)
    end

    # ユーザが自分で始めた操作は、配送を止めているサーバにも送る(Mastodonと同じ)
    it 'sends the request even to a server that delivery has been stopped for' do
      stopped_server
      remote_answers({ success: true, code: 202 })

      described_class.perform_now(follow)

      expect(sender).to have_received(:send_activity).with(hash_including(target_inbox: inbox))
    end
  end

  describe SendBlockJob do
    it 'delivers the Block again later when the server does not answer' do
      block = create(:block, actor: me, target_actor: remote)
      remote_answers(no_answer)

      expect { described_class.perform_now(block) }
        .to have_enqueued_job(RedeliverActivityJob).with(hash_including('type' => 'Block', 'id' => block.ap_id), inbox, me.id, 1)
    end

    it 'does not deliver again when the server refuses the Block' do
      block = create(:block, actor: me, target_actor: remote)
      remote_answers(gone)

      expect(jobs_enqueued { described_class.perform_now(block) }).to be_empty
    end
  end

  describe RedeliverActivityJob do
    before { remote_answers({ success: true, code: 202 }) }

    def redeliver(payload, **)
      described_class.perform_now(payload, inbox, me.id, 3, **)
    end

    it 'delivers a follow request that is still wanted, even to a server that delivery has been stopped for' do
      follow = create(:follow, actor: me, target_actor: remote, accepted: false)
      stopped_server

      redeliver({ 'type' => 'Follow', 'id' => follow.follow_activity_ap_id }, bypass_availability: true)

      expect(sender).to have_received(:send_activity)
    end

    it 'keeps delivering to a stopped server on the following retries' do
      follow = create(:follow, actor: me, target_actor: remote, accepted: false)
      payload = { 'type' => 'Follow', 'id' => follow.follow_activity_ap_id }
      remote_answers(no_answer)

      expect { redeliver(payload, bypass_availability: true) }
        .to have_enqueued_job(described_class).with(payload, inbox, me.id, 4, bypass_availability: true)
    end

    it 'does not deliver a follow request that was cancelled in the meantime' do
      redeliver({ 'type' => 'Follow', 'id' => 'https://test.localhost/follows/cancelled' }, bypass_availability: true)

      expect(sender).not_to have_received(:send_activity)
    end

    it 'does not deliver a Block that was lifted in the meantime' do
      redeliver({ 'type' => 'Block', 'id' => 'https://test.localhost/blocks/lifted' })

      expect(sender).not_to have_received(:send_activity)
    end

    it 'delivers a Block that is still in place' do
      block = create(:block, actor: me, target_actor: remote)

      redeliver({ 'type' => 'Block', 'id' => block.ap_id })

      expect(sender).to have_received(:send_activity)
    end

    it 'does not deliver the Accept of a follower who was removed in the meantime' do
      accept = { 'type' => 'Accept', 'id' => "#{me.ap_id}#accepts/follows/1",
                 'object' => { 'type' => 'Follow', 'id' => 'https://far.example/follows/1' } }

      redeliver(accept)

      expect(sender).not_to have_received(:send_activity)
    end

    it 'delivers the Accept of a follower who is still following' do
      follow = create(:follow, actor: remote, target_actor: me, accepted: true)
      accept = { 'type' => 'Accept', 'id' => "#{me.ap_id}#accepts/follows/#{follow.id}",
                 'object' => { 'type' => 'Follow', 'id' => follow.follow_activity_ap_id } }

      redeliver(accept)

      expect(sender).to have_received(:send_activity)
    end

    # 引用の承認リクエストへの応答(objectはFollowではない)は、フォローの有無を調べずに送る
    it 'delivers an Accept of something other than a Follow' do
      redeliver({ 'type' => 'Accept', 'id' => "#{me.ap_id}#accepts/quote_requests/1",
                  'object' => 'https://far.example/users/bob#quote_requests/1' })

      expect(sender).to have_received(:send_activity)
    end

    it 'does not deliver a quote request whose quote has been approved or removed in the meantime' do
      redeliver({ 'type' => 'QuoteRequest', 'id' => "#{me.ap_id}#quote_requests/0" })

      expect(sender).not_to have_received(:send_activity)
    end
  end
end
