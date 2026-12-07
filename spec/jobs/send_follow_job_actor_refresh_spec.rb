# frozen_string_literal: true

require 'rails_helper'

# フォロー・ブロックの宛先のinboxが受け取らないと答えたら、相手のアクターを取り直し、
# inboxが移っていれば新しい方へ1度だけ送る
RSpec.describe SendFollowJob do
  include ActiveJob::TestHelper

  let(:owner) { create(:actor, local: true) }
  let(:old_inbox) { 'https://remote.example.com/old-inbox' }
  let(:new_inbox) { 'https://remote.example.com/new-inbox' }
  let(:target) { create(:actor, :remote, inbox_url: old_inbox, shared_inbox_url: nil) }
  let!(:follow) { create(:follow, actor: owner, target_actor: target, accepted: false) }
  let(:sender) { instance_double(ActivitySender) }
  let(:sent_to) { [] }
  let(:refusal) { { success: false, code: 404, error: '404 - not found' } }

  # 相手のサーバのアクターの文書。inbox は refreshed_inbox を指す
  def actor_document(refreshed_inbox)
    JSON.parse(target.raw_data.presence || '{}').merge(
      'id' => target.ap_id, 'type' => 'Person', 'preferredUsername' => target.username,
      'inbox' => refreshed_inbox, 'outbox' => target.outbox_url,
      'publicKey' => { 'id' => "#{target.ap_id}#main-key", 'owner' => target.ap_id, 'publicKeyPem' => target.public_key }
    )
  end

  # answers: inboxのURLごとの応答
  def remote_answers(answers, refreshed_inbox: new_inbox)
    allow(ActivitySender).to receive(:new).and_return(sender)
    allow(sender).to receive(:send_activity) do |target_inbox:, **|
      sent_to << target_inbox
      answers.fetch(target_inbox)
    end
    allow_any_instance_of(ActorFetcher).to receive(:fetch_actor_data).and_return(actor_document(refreshed_inbox))
    allow_any_instance_of(ActorFetcher).to receive(:validate_url_for_ssrf!).and_return(true)
  end

  it 'picks up a moved inbox when the old one refuses the request' do
    remote_answers({ old_inbox => refusal, new_inbox => refusal })

    described_class.perform_now(follow)

    expect(target.reload.inbox_url).to eq(new_inbox)
  end

  it 'sends the request once more, to the moved inbox, and keeps the follow request when that inbox takes it' do
    remote_answers({ old_inbox => refusal, new_inbox => { success: true, code: 202 } })

    expect { described_class.perform_now(follow) }.not_to have_enqueued_job(RedeliverActivityJob)

    expect(sent_to).to eq([old_inbox, new_inbox])
    expect(Follow.exists?(follow.id)).to be(true)
  end

  it 'removes the follow request without a third attempt when the moved inbox refuses it too' do
    remote_answers({ old_inbox => refusal, new_inbox => refusal })

    described_class.perform_now(follow)

    expect(sent_to).to eq([old_inbox, new_inbox])
    expect(Follow.exists?(follow.id)).to be(false)
  end

  it 'does not send again when the inbox has not moved' do
    remote_answers({ old_inbox => refusal }, refreshed_inbox: old_inbox)

    described_class.perform_now(follow)

    expect(sent_to).to eq([old_inbox])
    expect(Follow.exists?(follow.id)).to be(false)
  end

  it 'leaves the redelivery to the moved inbox when that inbox does not answer' do
    remote_answers({ old_inbox => refusal, new_inbox => { success: false, error: 'Timeout: execution expired' } })

    expect { described_class.perform_now(follow) }
      .to have_enqueued_job(RedeliverActivityJob)
      .with(hash_including('type' => 'Follow'), new_inbox, owner.id, 1, bypass_availability: true)
    expect(Follow.exists?(follow.id)).to be(true)
  end

  it 'sends a Block once more, to the moved inbox' do
    block = create(:block, actor: owner, target_actor: target)
    remote_answers({ old_inbox => refusal, new_inbox => { success: true, code: 202 } })

    SendBlockJob.perform_now(block)

    expect(sent_to).to eq([old_inbox, new_inbox])
  end
end
