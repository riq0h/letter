# frozen_string_literal: true

require 'rails_helper'

# リレーを消すときは、そのリレーから届いた投稿の印を区切って外してから消す。投稿は消さない
RSpec.describe DestroyRelayJob do
  let(:remote_actor) { create(:actor, :remote) }
  let(:sender) { instance_double(ActivitySender, send_activity: { success: true, code: 202 }) }

  before do
    # 購読をやめるUndoは、このサーバのアカウントが送る
    create(:actor)
    allow(ActivitySender).to receive(:new).and_return(sender)
  end

  def post_from(relay)
    create(:activity_pub_object, :note, :remote, actor: remote_actor).tap { |post| post.update_column(:relay_id, relay.id) }
  end

  it 'removes the relay and keeps the posts from it, without the mark' do
    relay = create(:relay)
    posts = Array.new(3) { post_from(relay) }
    other_relay = create(:relay)
    other_post = post_from(other_relay)

    described_class.perform_now(relay.id)

    expect(Relay.exists?(relay.id)).to be(false)
    expect(ActivityPubObject.where(id: posts.map(&:id)).pluck(:relay_id)).to eq([nil, nil, nil])
    expect(other_post.reload.relay_id).to eq(other_relay.id)
  end

  it 'stops the subscription before removing a relay still subscribed' do
    relay = create(:relay, :accepted)

    described_class.perform_now(relay.id)

    expect(sender).to have_received(:send_activity).with(hash_including(target_inbox: relay.inbox_url))
    expect(Relay.exists?(relay.id)).to be(false)
  end

  it 'does nothing for a relay already removed' do
    expect { described_class.perform_now(0) }.not_to raise_error
  end
end
