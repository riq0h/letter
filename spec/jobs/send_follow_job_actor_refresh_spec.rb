# frozen_string_literal: true

require 'rails_helper'

# フォローの送信に失敗したら、相手のアクターを取り直してから送り直す(inboxが移っていれば新しい方へ送る)
RSpec.describe SendFollowJob do
  include ActiveJob::TestHelper

  it 'picks up a moved inbox before the retry' do
    owner = create(:actor, local: true)
    target = create(:actor, :remote, inbox_url: 'https://remote.example.com/old-inbox', shared_inbox_url: nil)
    follow = create(:follow, actor: owner, target_actor: target, accepted: false)
    sender = instance_double(ActivitySender, send_activity: { success: false, code: 404 })
    allow(ActivitySender).to receive(:new).and_return(sender)
    document = JSON.parse(target.raw_data.presence || '{}').merge(
      'id' => target.ap_id, 'type' => 'Person', 'preferredUsername' => target.username,
      'inbox' => 'https://remote.example.com/new-inbox', 'outbox' => target.outbox_url,
      'publicKey' => { 'id' => "#{target.ap_id}#main-key", 'owner' => target.ap_id, 'publicKeyPem' => target.public_key }
    )
    allow_any_instance_of(ActorFetcher).to receive(:fetch_actor_data).and_return(document)
    allow_any_instance_of(ActorFetcher).to receive(:validate_url_for_ssrf!).and_return(true)

    described_class.perform_now(follow)

    expect(target.reload.inbox_url).to eq('https://remote.example.com/new-inbox')
  end
end
