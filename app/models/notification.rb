# frozen_string_literal: true

class Notification < ApplicationRecord
  # アソシエーション
  belongs_to :account, class_name: 'Actor', inverse_of: :notifications
  belongs_to :from_account, class_name: 'Actor', inverse_of: :sent_notifications

  # ポリモーフィック関連（activity_type + activity_id）
  def activity
    return nil unless activity_type && activity_id

    case activity_type
    when 'Follow'
      Follow.find_by(id: activity_id)
    when 'ActivityPubObject'
      ActivityPubObject.find_by(id: activity_id)
    when 'FeatureAuthorization'
      FeatureAuthorization.find_by(id: activity_id)
    when 'Collection'
      Collection.find_by(id: activity_id)
    end
  end

  # コレクションについての通知の、そのコレクション(Mastodonの Notification#target_collection)
  def target_collection
    case notification_type
    when 'added_to_collection' then activity&.collection
    when 'collection_update' then activity
    end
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
  # (v1のdismissと同じ。Moshidonは既読位置の通知を一覧の中から探すので、無くなると未読の数を誤る)。
  # 移す先は一覧に出る通知に限る(絞り込まれた通知は一覧に出ないので、そこを指すと同じことになる)
  # 絞り込まれた通知を消したときは、その送り主のリクエストの数も数え直す
  def self.remove_all!(scope)
    rows = scope.pluck(:id, :account_id, :from_account_id, :filtered)
    return if rows.empty?

    ids = rows.map(&:first)
    Marker.for_timeline('notifications').where(actor_id: rows.map(&:second).uniq, last_read_id: ids.map(&:to_s)).find_each do |marker|
      older = unfiltered.where(account_id: marker.actor_id, id: ...marker.last_read_id.to_i)
                        .where.not(id: ids).order(id: :desc).first
      older ? marker.update!(last_read_id: older.id.to_s) : marker.destroy!
    end
    where(id: ids).delete_all
    rows.select(&:last).map { |(_, account_id, from_account_id)| [account_id, from_account_id] }.uniq
        .each { |account_id, from_account_id| NotificationRequest.reconsider!(account_id, from_account_id) }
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
    quoted_update
    admin.sign_up
    admin.report
    added_to_collection
    collection_update
  ].freeze

  # コレクションについての通知(Mastodon 4.6)。どちらも、知らないクライアントには代わりの文(fallback)で示す種類
  COLLECTION_TYPES = %w[added_to_collection collection_update].freeze

  # バリデーション
  validates :notification_type, inclusion: { in: TYPES }
  validates :activity_type, presence: true
  validates :activity_id, presence: true

  # コールバック
  # 絞り込まれた通知を消したら、その送り主のリクエストの数を数え直す
  after_destroy -> { NotificationRequest.reconsider!(account_id, from_account_id) }, if: :filtered?
  # 定義した順に実行される。プッシュ通知はアイコンを決めるために相手のサーバへの確認を待つことがあるので、
  # ストリーミングへの配信を先にする。
  # 方針で絞り込まれた通知(filtered)は、どちらにも出さない(MastodonのNotifyServiceと同じ)
  after_commit :publish_to_streaming, on: :create, unless: :filtered?
  after_commit :send_push_notification, on: :create, unless: :filtered?

  # スコープ
  scope :unread, -> { where(read: false) }
  scope :unfiltered, -> { where(filtered: false) }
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

  # 引用した投稿が編集されたことの通知(Mastodonの quoted_update)。通知が指すのは引用した側(受信者)の投稿で、
  # 送り主は引用された投稿を編集した人。同じ投稿の前の編集の通知は、新しい通知に置き換える
  def self.create_quoted_update_notification(quote_post)
    attrs = { account: quote_post.actor, from_account: quote_post.quoted_object.actor, activity_type: 'ActivityPubObject',
              activity_id: quote_post[:object_id].to_s, notification_type: 'quoted_update' }
    where(attrs).destroy_all
    safe_create!(attrs)
  end

  # 他サーバの人のコレクションに載ったことの通知。送り主はコレクションの持ち主
  def self.create_added_to_collection_notification(authorization)
    safe_create!(
      account: authorization.actor,
      from_account: authorization.collection_owner,
      activity_type: 'FeatureAuthorization',
      activity_id: authorization.id.to_s,
      notification_type: 'added_to_collection'
    )
  end

  # 載っているコレクションを持ち主が編集したことの通知。同じコレクションの前の編集の通知は、新しい通知に置き換える
  def self.create_collection_update_notification(collection, recipient)
    attrs = { account: recipient, from_account: collection.account, activity_type: 'Collection',
              activity_id: collection.id.to_s, notification_type: 'collection_update' }
    remove_all!(where(attrs))
    safe_create!(attrs)
  end

  # 重複時にRecordNotUniqueを安全に処理する共通メソッド。
  # 受信者の方針(NotificationPolicy)に当たる通知は、絞り込んで(filtered)作るか、作らない
  def self.safe_create!(attrs)
    # 受信者がローカルユーザでない通知は作成しない（全作成パス共通の防衛線）。
    # 通知APIはローカルユーザしか認証できないため、リモート宛は読まれることがない
    return nil unless attrs[:account]&.local?
    return nil if dropped?(attrs[:account], attrs[:from_account])
    return nil if conversation_muted?(attrs)
    return nil if blocked_mention?(attrs)

    verdict = policy_verdict(attrs)
    return nil if verdict == :drop

    notification = create!(attrs.merge(filtered: verdict == :filter))
    NotificationRequest.record!(notification)
    notification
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
    recipient.domain_blocking?(sender) && !recipient.following.exists?(sender.id)
  end

  # 受信者がミュートした会話の投稿についての通知か(Mastodonの NotifyService の conversation_muted? と同じ)。
  # 返信・お気に入り・ブースト・引用・投票の終了・編集のどれも、会話をミュートしていれば作らない
  def self.conversation_muted?(attrs)
    return false unless attrs[:activity_type] == 'ActivityPubObject'
    return false unless attrs[:account].conversation_mutes.exists?

    attrs[:account].muting_conversation?(status_of(attrs))
  end

  # メンションの通知で、その投稿がメンションしている相手か返信先の作者に、受信者がブロックした相手か、通知も
  # ミュートした相手がいるか(Mastodonの NotifyService の blocked_mention?、FeedManager#filter_from_mentions? と同じ)。
  # 投稿の作者は dropped? が見る
  def self.blocked_mention?(attrs)
    return false unless attrs[:notification_type] == 'mention'

    status = status_of(attrs)
    return false unless status

    recipient = attrs[:account]
    involved = (status.mentions.pluck(:actor_id) << status.reply_parent&.actor_id).compact.uniq - [recipient.id]
    return false if involved.empty?

    recipient.blocks.exists?(target_actor_id: involved) ||
      recipient.active_mutes.exists?(target_actor_id: involved, notifications: true)
  end

  def self.policy_verdict(attrs)
    type = attrs[:notification_type]
    return :accept unless NotificationScreening::FILTERABLE_TYPES.include?(type)

    # 投稿を見るのは、非公開のメンションの方針だけ
    NotificationScreening.new(recipient: attrs[:account], sender: attrs[:from_account], type: type,
                              status: (status_of(attrs) if type == 'mention')).verdict
  end

  # 通知が指す投稿(投稿についての通知のとき)
  def self.status_of(attrs)
    ActivityPubObject.find_by(id: attrs[:activity_id]) if attrs[:activity_type] == 'ActivityPubObject'
  end

  private

  def publish_to_streaming
    StreamingEvent.publish_notification(self)
  end

  def send_push_notification
    case notification_type
    when 'follow', 'follow_request'
      send_follow_notification
    when 'mention', 'status', 'update', 'poll', 'quoted_update'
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
    when 'quoted_update'
      WebPushDelivery.deliver_quoted_update_notification(status, from_account, account, id)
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
