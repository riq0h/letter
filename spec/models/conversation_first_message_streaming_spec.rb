# frozen_string_literal: true

require 'rails_helper'

# 会話を作ったのと同じトランザクションで最初のメッセージを付けても、ストリーミングへ配る
RSpec.describe Conversation do
  it 'publishes a conversation that was created together with its first message' do
    owner = create(:actor, username: 'owner', local: true)
    partner = create(:actor, :remote)
    message = create(:activity_pub_object, actor: owner, visibility: 'direct')
    allow(StreamingEvent).to receive(:publish_conversation)

    conversation = nil
    described_class.transaction do
      conversation = described_class.find_or_create_for_actors([owner, partner])
      conversation.update_last_status!(message)
    end

    expect(StreamingEvent).to have_received(:publish_conversation).with(conversation, [owner.id])
  end
end
