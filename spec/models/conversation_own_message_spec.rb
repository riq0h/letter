# frozen_string_literal: true

require 'rails_helper'

# 自分が送ったメッセージでは、会話を未読にしない(Mastodonの AccountConversation.add_status と同じ)
RSpec.describe Conversation do
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:partner) { create(:actor, :remote) }
  let(:conversation) { described_class.find_or_create_for_actors([owner, partner]) }

  it 'stays read when the user sends a message' do
    message = create(:activity_pub_object, actor: owner, visibility: 'direct')

    conversation.update_last_status!(message)

    expect(conversation.reload).to have_attributes(unread: false, last_status_id: message.id)
  end

  it 'becomes unread when the partner sends a message' do
    message = create(:activity_pub_object, :remote, actor: partner, visibility: 'direct')

    conversation.update_last_status!(message)

    expect(conversation.reload.unread).to be(true)
  end

  it 'keeps its place in the list when it is read' do
    conversation.update!(unread: true, updated_at: 2.days.ago)

    conversation.mark_as_read!

    expect(conversation.reload.updated_at).to be < 1.day.ago
  end
end
