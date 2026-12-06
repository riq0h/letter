# frozen_string_literal: true

require 'rails_helper'

# ミュートした会話の投稿についての通知は作らない(Mastodonの NotifyService の conversation_muted? と同じ)
RSpec.describe Notification do
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:sender) { create(:actor, :remote, domain: 'remote.example') }
  let(:root) { create(:activity_pub_object, :note, actor: owner) }
  let(:reply) { create(:activity_pub_object, :note, :remote, actor: sender, in_reply_to_ap_id: root.ap_id) }

  def notify(status, type: 'mention', from: sender)
    described_class.safe_create!(account: owner, from_account: from, notification_type: type,
                                 activity_type: 'ActivityPubObject', activity_id: status.id.to_s)
  end

  it 'puts a reply into the conversation of its parent' do
    expect(reply.conversation_key).to eq(root.conversation_key)
  end

  it 'drops a mention in a muted conversation' do
    owner.mute_conversation!(root)

    expect(notify(reply)).to be_nil
    expect(described_class.count).to eq(0)
  end

  it 'drops favourites and boosts of a status in a muted conversation' do
    owner.mute_conversation!(reply)

    expect(notify(root, type: 'favourite')).to be_nil
    expect(notify(root, type: 'reblog')).to be_nil
  end

  it 'drops the end of the own poll in a muted conversation' do
    owner.mute_conversation!(root)

    expect(notify(root, type: 'poll', from: owner)).to be_nil
  end

  it 'creates no notification through a mention in a muted conversation' do
    owner.mute_conversation!(root)

    expect { Mention.create!(object: reply, actor: owner) }.not_to change(described_class, :count)
  end

  it 'still notifies about other conversations' do
    owner.mute_conversation!(root)
    other = create(:activity_pub_object, :note, :remote, actor: sender)

    expect(notify(other)).to be_present
  end

  it 'notifies again after the conversation is unmuted' do
    owner.mute_conversation!(root)
    owner.unmute_conversation!(reply)

    expect(notify(reply)).to be_present
  end

  it 'still notifies about follows while a conversation is muted' do
    owner.mute_conversation!(root)
    follow = create(:follow, actor: sender, target_actor: owner, accepted: true)

    expect(described_class.create_follow_notification(follow)).to be_present
  end

  it 'uses the value given at saving for a status without conversation_ap_id' do
    root.update_column(:conversation_ap_id, nil)

    expect(root.reload.conversation_key).to eq(root.ap_id)
  end

  it 'removes the mutes with the account' do
    owner.mute_conversation!(root)

    expect { owner.destroy! }.to change(ConversationMute, :count).by(-1)
  end
end
