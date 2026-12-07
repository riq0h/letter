# frozen_string_literal: true

require 'rails_helper'

# ブロックの解除は、送ったBlockと同じidのBlockを埋め込んで伝える。
# idが違うと、元のBlockのidで突き合わせる相手ではブロックが解除されない
RSpec.describe SendUnblockJob do
  let(:actor) { create(:actor, local: true) }
  let(:target) { create(:actor, :remote) }
  let(:sender) { instance_double(ActivitySender) }
  let(:sent) { [] }

  before do
    allow(ActivitySender).to receive(:new).and_return(sender)
    allow(sender).to receive(:send_activity) do |activity:, **|
      sent << activity
      { success: true, code: 202 }
    end
  end

  it 'sends the Block with the id of the block record' do
    block = create(:block, actor: actor, target_actor: target)

    SendBlockJob.perform_now(block)

    expect(sent.last).to include('type' => 'Block', 'id' => block.ap_id, 'object' => target.ap_id)
  end

  it 'embeds the Block with the same id when unblocking' do
    block = create(:block, actor: actor, target_actor: target)
    SendBlockJob.perform_now(block)
    block_id = sent.last['id']

    expect { block.unblock! }
      .to have_enqueued_job(described_class).with(actor.ap_id, target.ap_id, target.inbox_url, block_ap_id: block.ap_id)
    described_class.perform_now(actor.ap_id, target.ap_id, target.inbox_url, block_ap_id: block.ap_id)

    expect(sent.last).to include('type' => 'Undo', 'actor' => actor.ap_id)
    expect(sent.last['object']).to eq(
      'type' => 'Block', 'id' => block_id, 'actor' => actor.ap_id, 'object' => target.ap_id
    )
  end

  it 'keeps the Block id when the delivery is retried' do
    allow(sender).to receive(:send_activity).and_return({ success: false, code: 500 })
    block_id = 'https://test.example/blocks/1'

    expect { described_class.perform_now(actor.ap_id, target.ap_id, target.inbox_url, block_ap_id: block_id) }
      .to have_enqueued_job(RedeliverActivityJob)
      .with(hash_including('type' => 'Undo', 'object' => hash_including('id' => block_id)), target.inbox_url, actor.id, 1)
  end

  it 'still runs a job queued without the Block id' do
    described_class.perform_now(actor.ap_id, target.ap_id, target.inbox_url, 2)

    expect(sent.last['object']).to include('type' => 'Block', 'object' => target.ap_id)
    expect(sent.last['object']['id']).to be_present
  end
end
