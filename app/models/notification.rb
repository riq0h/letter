# frozen_string_literal: true

class Notification < ApplicationRecord
  # アソシエーション
  belongs_to :account, class_name: 'Actor', inverse_of: :notifications
  belongs_to :from_account, class_name: 'Actor', inverse_of: :sent_notifications

  # from_accountのエイリアス（NotificationSerializer互換）
  alias from_actor from_account

  # ポリモーフィック関連（activity_type + activity_id）
  def activity
    return nil unless activity_type && activity_id

    case activity_type
    when 'Follow'
      Follow.find_by(id: activity_id)
    when 'ActivityPubObject'
      ActivityPubObject.find_by(id: activity_id)
    end
  end

  # ステータス関連の通知の場合、対象のActivityPubObjectを返す
  def target_object
    return nil unless activity_type == 'ActivityPubObject'

    ActivityPubObject.find_by(id: activity_id)
  end

  # 消えた投稿・フォロー(フォローリクエスト)を指す通知を消す(Mastodonは通知を元の活動と一緒に消す)
  def self.remove_for_activity!(activity_type, activity_id)
    remove_all!(where(activity_type: activity_type, activity_id: activity_id.to_s))
  end

  # 取り消されたお気に入り・ブーストの通知を消す。object_id は Ruby の Object#object_id と同じ名前なので、列として読む
  def self.remove_for_interaction!(notification_type, interaction)
    remove_all!(where(from_account_id: interaction.actor_id, notification_type: notification_type,
                      activity_type: 'ActivityPubObject', activity_id: interaction[:object_id].to_s))
  end

  # 通知を消す。既読位置(マーカー)がその通知なら、それより前(古い方)の残る通知に移す
  # (v1のdismissと同じ。Moshidonは既読位置の通知を一覧の中から探すので、無くなると未読の数を誤る)
  def self.remove_all!(scope)
    rows = scope.pluck(:id, :account_id)
    return if rows.empty?

    ids = rows.map(&:first)
    Marker.for_timeline('notifications').where(actor_id: rows.map(&:last).uniq, last_read_id: ids.map(&:to_s)).find_each do |marker|
      older = where(account_id: marker.actor_id, id: ...marker.last_read_id.to_i).where.not(id: ids).order(id: :desc).first
      older ? marker.update!(last_read_id: older.id.to_s) : marker.destroy!
    end
    where(id: ids).delete_all
  end

  # 通知タイプの定義
  TYPES = %w[
    mention
    status
    reblog
    follow
    follow_request
    favourite
    poll
    update
    quote
    admin.sign_up
    admin.report
  ].freeze

  # バリデーション
  validates :notification_type, inclusion: { in: TYPES }
  validates :activity_type, presence: true
  validates :activity_id, presence: true

  # コールバック
  # 定義した順に実行される。プッシュ通知はアイコンを決めるために相手のサーバへの確認を待つことがあるので、
  # ストリーミングへの配信を先にする
  after_commit :publish_to_streaming, on: :create
  after_commit :send_push_notification, on: :create

  # スコープ
  scope :unread, -> { where(read: false) }
  scope :recent, -> { order(id: :desc) }
  scope :for_account, ->(account) { where(account: account) }
  scope :of_type, ->(type) { where(notification_type: type) }

  # 既読にする
  def mark_as_read!
    update!(read: true)
  end

  # 通知作成のクラスメソッド
  def self.create_follow_notification(follow)
    safe_create!(
      account: follow.target_actor,
      from_account: follow.actor,
      activity_type: 'Follow',
      activity_id: follow.id.to_s,
      notification_type: 'follow'
    )
  end

  def self.create_follow_request_notification(follow)
    safe_create!(
      account: follow.target_actor,
      from_account: follow.actor,
      activity_type: 'Follow',
      activity_id: follow.id.to_s,
      notification_type: 'follow_request'
    )
  end

  def self.create_mention_notification(mention, status)
    safe_create!(
      account: mention.actor,
      from_account: status.actor,
      activity_type: 'ActivityPubObject',
      activity_id: status.id.to_s,
      notification_type: 'mention'
    )
  end

  def self.create_favourite_notification(favourite, status)
    safe_create!(
      account: status.actor,
      from_account: favourite.actor,
      activity_type: 'ActivityPubObject',
      activity_id: status.id.to_s,
      notification_type: 'favourite'
    )
  end

  def self.create_reblog_notification(reblog, original_status)
    safe_create!(
      account: original_status.actor,
      from_account: reblog.actor,
      activity_type: 'ActivityPubObject',
      activity_id: original_status.id.to_s,
      notification_type: 'reblog'
    )
  end

  def self.create_quote_notification(quote_post, quoted_status)
    safe_create!(
      account: quoted_status.actor,
      from_account: quote_post.actor,
      activity_type: 'ActivityPubObject',
      activity_id: quote_post.object.id.to_s,
      notification_type: 'quote'
    )
  end

  # フォロー中で通知を有効にした相手(follows.notify)の新しい投稿の通知
  def self.create_status_notification(status, recipient)
    safe_create!(
      account: recipient,
      from_account: status.actor,
      activity_type: 'ActivityPubObject',
      activity_id: status.id.to_s,
      notification_type: 'status'
    )
  end

  # ブーストした投稿が編集されたことの通知。同じ投稿の前の編集の通知は、新しい通知に置き換える
  def self.create_update_notification(status, recipient)
    attrs = { account: recipient, from_account: status.actor, activity_type: 'ActivityPubObject',
              activity_id: status.id.to_s, notification_type: 'update' }
    where(attrs).destroy_all
    safe_create!(attrs)
  end

  # 重複時にRecordNotUniqueを安全に処理する共通メソッド
  def self.safe_create!(attrs)
    # 受信者がローカルユーザでない通知は作成しない（全作成パス共通の防衛線）。
    # 通知APIはローカルユーザしか認証できないため、リモート宛は読まれることがない
    return nil unless attrs[:account]&.local?
    return nil if dropped?(attrs[:account], attrs[:from_account])
    return nil if conversation_muted?(attrs)

    create!(attrs)
  rescue ActiveRecord::RecordNotUnique
    Rails.logger.debug { "Duplicate notification skipped: #{attrs[:notification_type]}" }
    nil
  end

  # 受信者がこの相手からの通知を受け取らない条件。Mastodonの NotifyService::DropCondition のうち、
  # ブロック・ミュート・ドメインブロックの判定と同じ。投稿やお気に入りなどの活動そのものは受け取り、
  # 通知だけを作らない
  def self.dropped?(recipient, sender)
    return false if sender.nil? || sender == recipient
    return true if recipient.blocking?(sender)
    return true if recipient.active_mutes.exists?(target_actor: sender, notifications: true)

    # ドメインブロックしたサーバの相手でも、フォローしている相手からの通知は受け取る
    sender.domain.present? && recipient.domain_blocking?(sender.domain.downcase) && !recipient.following.exists?(sender.id)
  end

  # 受信者がミュートした会話の投稿についての通知か(Mastodonの NotifyService の conversation_muted? と同じ)。
  # 返信・お気に入り・ブースト・引用・投票の終了・編集のどれも、会話をミュートしていれば作らない
  def self.conversation_muted?(attrs)
    return false unless attrs[:activity_type] == 'ActivityPubObject'
    return false unless attrs[:account].conversation_mutes.exists?

    attrs[:account].muting_conversation?(ActivityPubObject.find_by(id: attrs[:activity_id]))
  end

  private

  def publish_to_streaming
    StreamingEvent.publish_notification(self)
  end

  def send_push_notification
    case notification_type
    when 'follow', 'follow_request'
      send_follow_notification
    when 'mention', 'status', 'update', 'poll'
      send_status_notification
    when 'favourite', 'reblog', 'quote'
      send_interaction_notification
    end
  rescue StandardError => e
    Rails.logger.error "Failed to send push notification: #{e.message}"
  end

  def send_follow_notification
    if notification_type == 'follow'
      WebPushDelivery.deliver_follow_notification(from_account, account, id)
    else
      WebPushDelivery.deliver_follow_request_notification(from_account, account, id)
    end
  end

  def send_status_notification
    status = activity
    return unless status

    case notification_type
    when 'mention'
      WebPushDelivery.deliver_mention_notification(status, account, id)
    when 'poll'
      WebPushDelivery.deliver_poll_notification(status, account, id)
    when 'status'
      WebPushDelivery.deliver_status_notification(status, account, id)
    when 'update'
      WebPushDelivery.deliver_update_notification(status, account, id)
    end
  end

  def send_interaction_notification
    status = activity
    return unless status

    case notification_type
    when 'favourite'
      favourite = Favourite.find_by(actor: from_account, object: status)
      WebPushDelivery.deliver_favourite_notification(favourite, id) if favourite
    when 'reblog'
      reblog = Reblog.find_by(actor: from_account, object: status)
      WebPushDelivery.deliver_reblog_notification(reblog, id) if reblog
    when 'quote'
      quote_post = QuotePost.find_by(object: status)
      WebPushDelivery.deliver_quote_notification(quote_post, id) if quote_post
    end
  end
end
