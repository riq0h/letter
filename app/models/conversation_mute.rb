# frozen_string_literal: true

# 会話(スレッド)のミュート(Mastodonの ConversationMute と同じ)。
# 会話は投稿の conversation_key(objects.conversation_ap_id)で表す
class ConversationMute < ApplicationRecord
  belongs_to :actor

  validates :conversation_ap_id, presence: true, uniqueness: { scope: :actor_id }
end
