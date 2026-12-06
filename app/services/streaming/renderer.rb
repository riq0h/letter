# frozen_string_literal: true

module Streaming
  # 出来事を、受け取る人から見たMastodon APIの形(JSON文字列)にする。お気に入り済みかどうかなどは
  # 人ごとに違うので人ごとに作り、同じものは1度だけ組み立てる。見せないものはnilを返す
  class Renderer
    include TimelineItemSerializer
    include NotificationHelper
    include ConversationSerializer

    STATUS_INCLUDES = {
      actor: { avatar_attachment: :blob, header_attachment: :blob },
      media_attachments: { file_attachment: :blob, thumbnail_attachment: :blob },
      poll: [], tags: [],
      mentions: { actor: { avatar_attachment: :blob, header_attachment: :blob } }
    }.freeze

    attr_reader :current_user

    def initialize(user)
      @current_user = user
      @memo = {}
    end

    # ホームに加わった投稿かブースト。ホームのタイムラインに出さないものならnil
    def home_item(sort_id)
      memoize(:home_item, sort_id) do
        item = timeline_query.home_feed_item(sort_id)
        next unless item
        next if status_filter_matcher.hidden?(item.is_a?(Reblog) ? item.object : item, 'home')

        if item.is_a?(Reblog)
          preload_event([item.object], accounts: [item.actor])
        else
          preload_event([item])
        end
        serialize_timeline_item(item).to_json
      end
    end

    # 編集された投稿。この人のホームに(ブーストされた形も含めて)出ているものだけ
    def home_status(status_id)
      return unless memoize(:in_home, status_id) { timeline_query.home_feed_includes?(status_id) }

      status(status_id, filter_context: 'home')
    end

    # 購読しているタイムラインに載る投稿
    def timeline_status(subscription, status_id)
      return unless in_timeline?(subscription, status_id)

      status(status_id, filter_context: subscription.list? ? 'home' : 'public')
    end

    # filter_context: 流す先の一覧の文脈。hideのフィルタがその文脈で一致した投稿は流さない
    def status(status_id, filter_context: nil)
      status = memoize(:status_record, status_id) do
        record = ActivityPubObject.includes(STATUS_INCLUDES).find_by(id: status_id)
        record if record&.visible_to?(current_user)
      end
      return unless status
      return if filter_context && status_filter_matcher.hidden?(status, filter_context)

      memoize(:status, status_id) do
        preload_event([status])
        serialized_status(status).to_json
      end
    end

    def notification(notification_id)
      memoize(:notification, notification_id) do
        notification = current_user.notifications.find_by(id: notification_id)
        next unless notification

        objects = preload_activity_pub_objects([notification])
        next if filtered_out_notification?(notification, objects)

        preload_event(objects.values, accounts: [notification.from_account].compact)
        notification_json_with_preloaded(notification, objects).to_json
      end
    end

    def conversation(conversation_id)
      memoize(:conversation, conversation_id) do
        conversation = Conversation.for_actor(current_user).includes(:participants, :last_status)
                                   .find_by(id: conversation_id)
        next unless conversation

        preload_event([conversation.last_status].compact, accounts: conversation.participants.to_a)
        serialized_conversation(conversation).to_json
      end
    end

    private

    # 出来事ごとに先読みをやり直す(前の出来事の先読みを使い回すと、それに無い絵文字などが欠ける)。
    # 投稿の外に出すアカウント(ブーストした人・通知の送り主・会話の相手)も先読みする
    def preload_event(statuses, accounts: [])
      clear_preloaded_status_data
      preload_all_status_data(statuses)
      preload_account_data(accounts)
    end

    # シリアライザの一部はリクエストの引数を見る。リクエストの外なので空
    def params
      {}
    end

    def timeline_query(params = {})
      TimelineQuery.new(current_user, params)
    end

    # REST APIのタイムラインと同じ条件で、投稿がそのタイムラインに載るかを確かめる
    def in_timeline?(subscription, status_id)
      memoize(:in_timeline, subscription.name, status_id) do
        timeline_scope(subscription).except(:includes, :order, :limit).exists?(id: status_id)
      end
    end

    # ストリームの:local・:remote・:mediaは、REST APIのlocal・remote・only_mediaと同じ絞り込みにする
    def timeline_scope(subscription)
      query = timeline_query(local: subscription.local_only?, remote: subscription.remote_only?, only_media: subscription.media_only?)
      if subscription.public_timeline?
        query.public_timeline_scope
      elsif subscription.hashtag?
        query.hashtag_timeline_scope(subscription.param)
      else
        list = current_user.lists.find_by(id: subscription.param)
        list ? query.list_timeline_scope(list) : ActivityPubObject.none
      end
    end

    def memoize(*key)
      return @memo[key] if @memo.key?(key)

      @memo[key] = yield
    end
  end
end
