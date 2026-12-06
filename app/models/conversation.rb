# frozen_string_literal: true

class Conversation < ApplicationRecord
  # === アソシエーション ===
  has_many :conversation_participants, dependent: :destroy
  has_many :participants, through: :conversation_participants, source: :actor
  # 会話を消しても、メッセージ(投稿)は残す。投稿からの参照だけを外す
  has_many :statuses, class_name: 'ActivityPubObject', dependent: :nullify, inverse_of: :conversation
  belongs_to :last_status, class_name: 'ActivityPubObject', optional: true

  # 新しいメッセージが加わったら、参加しているこちらの人に配る(Streaming::Hub)。
  # 会話を作ったトランザクションの中で最初のメッセージを付けたときは、作成として確定するので、作成のときにも配る
  after_commit :publish_to_streaming, on: %i[create update], if: :saved_change_to_last_status_id?

  # === バリデーション ===
  validates :unread, inclusion: { in: [true, false] }

  # === スコープ ===
  scope :unread, -> { where(unread: true) }
  scope :recent, -> { order(updated_at: :desc) }
  scope :for_actor, ->(actor) { joins(:conversation_participants).where(conversation_participants: { actor: actor }) }

  # === インスタンスメソッド ===

  # 既読・未読の切り替えでは更新日時を変えない(会話の並びは最後のメッセージで決まり、既読にしても動かない)
  def mark_as_read!
    update_column(:unread, false)
  end

  def mark_as_unread!
    update_column(:unread, true)
  end

  # 新しいメッセージを会話の最後にする。こちらのユーザが送ったメッセージでは未読にしない
  # (MastodonのAccountConversation.add_status の unread = status.account_id != recipient.id と同じ。
  # 未読の印は会話に1つで、こちらのユーザは1人なので、送り主がこのサーバのアカウントかで決める)
  def update_last_status!(status)
    update!(
      last_status: status,
      unread: !status.actor&.local?,
      updated_at: Time.current
    )
  end

  def other_participants(current_actor)
    participants.where.not(id: current_actor.id)
  end

  def includes_actor?(actor)
    participants.include?(actor)
  end

  # === クラスメソッド ===

  def self.find_or_create_for_actors(actors)
    # 同じ参加者セットを持つ会話を検索
    actor_ids = actors.map(&:id).sort

    existing_conversation = joins(:conversation_participants)
                            .group('conversations.id')
                            .having('COUNT(conversation_participants.actor_id) = ? AND GROUP_CONCAT(conversation_participants.actor_id ORDER BY conversation_participants.actor_id) = ?',
                                    actor_ids.size, actor_ids.join(','))
                            .first

    return existing_conversation if existing_conversation

    # 新しい会話を作成
    transaction do
      conversation = create!(unread: false)
      actors.each do |actor|
        conversation.conversation_participants.create!(actor: actor)
      end
      conversation
    end
  rescue ActiveRecord::RecordNotUnique
    # 競合状態で既に作成されていた場合は再検索
    joins(:conversation_participants)
      .group('conversations.id')
      .having('COUNT(conversation_participants.actor_id) = ? AND GROUP_CONCAT(conversation_participants.actor_id ORDER BY conversation_participants.actor_id) = ?',
              actor_ids.size, actor_ids.join(','))
      .first
  end

  private

  def publish_to_streaming
    StreamingEvent.publish_conversation(self, participants.where(local: true).pluck(:id))
  end
end
