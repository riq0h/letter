# frozen_string_literal: true

# 絞り込まれた通知(notifications.filtered)を、送り主ごとにまとめたもの(Mastodonの NotificationRequest と同じ)。
# まとめるのはメンションと引用の通知だけ。受け入れる(accept!)と、その相手の絞り込まれた通知が通知の一覧に入り、
# 以後その相手の通知は絞り込まない。消す(dismiss!)と、その相手の絞り込まれた通知を消す
class NotificationRequest < ApplicationRecord
  # 数える通知の上限(Mastodonと同じ。これ以上は同じ数として返す)
  MAX_MEANINGFUL_COUNT = 100
  NOTIFICATION_TYPES = %w[mention quote].freeze

  belongs_to :account, class_name: 'Actor'
  belongs_to :from_account, class_name: 'Actor'

  before_save :prepare_notifications_count

  class << self
    # 絞り込まれた通知を、送り主のリクエストに加える。最後の投稿(last_status)は、その通知の投稿にする
    def record!(notification)
      return unless notification.filtered? && NOTIFICATION_TYPES.include?(notification.notification_type)

      request = find_or_initialize_by(account_id: notification.account_id, from_account_id: notification.from_account_id)
      request.last_status_id = notification.activity_id
      request.save!
    rescue ActiveRecord::RecordNotUnique
      find_by(account_id: notification.account_id, from_account_id: notification.from_account_id)
        &.update!(last_status_id: notification.activity_id)
    end

    # 通知が消えた後に、数を数え直す。絞り込まれた通知が残っていないリクエストは消す
    def reconsider!(account_id, from_account_id)
      find_by(account_id: account_id, from_account_id: from_account_id)&.reconsider_existence!
    end

    # ブロックした相手・ドメインブロックしたサーバの相手のリクエストと、受け入れの記録を消す
    # (Mastodonの AfterBlockService・BlockService・AfterBlockDomainFromAccountService と同じ)
    def forget_senders!(account, senders)
      where(account: account, from_account: senders).delete_all
      NotificationPermission.where(account: account, from_account: senders).delete_all
    end
  end

  def reconsider_existence!
    prepare_notifications_count
    notifications_count.positive? ? save! : destroy!
  end

  # 受け入れる。絞り込まれた通知は、メンション・引用のほかの種類も通知の一覧に入れ、非公開のメンションは会話に入れる
  def accept!
    transaction do
      NotificationPermission.grant!(account, from_account)
      add_direct_messages_to_conversations!
      filtered_notifications.update_all(filtered: false)
      self.class.where(id: id).delete_all
    end
  end

  def dismiss!
    transaction do
      Notification.remove_all!(filtered_notifications)
      self.class.where(id: id).delete_all
    end
  end

  private

  # 絞り込まれていた非公開のメンションを、古い順に会話へ入れる(MastodonのUnfilterNotificationsWorker#push_to_conversations!)。
  # 会話の最後のメッセージは、より新しいメッセージがあればそのままにする
  def add_direct_messages_to_conversations!
    status_ids = filtered_notifications.where(notification_type: 'mention', activity_type: 'ActivityPubObject')
                                       .pluck(:activity_id)
    ActivityPubObject.where(id: status_ids, visibility: 'direct', conversation_id: nil).order(:id).each do |status|
      conversation = Conversation.find_or_create_for_actors([status.actor, account, *status.mentioned_actors.where(local: true)])
      status.update!(conversation: conversation)
      conversation.update_last_status!(status) if conversation.last_status_id.nil? || conversation.last_status_id < status.id
    end
  end

  def filtered_notifications
    Notification.where(account_id: account_id, from_account_id: from_account_id, filtered: true)
  end

  def prepare_notifications_count
    self.notifications_count = filtered_notifications.where(notification_type: NOTIFICATION_TYPES)
                                                     .limit(MAX_MEANINGFUL_COUNT).count
  end
end
