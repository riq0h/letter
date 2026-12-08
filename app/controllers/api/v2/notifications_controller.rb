# frozen_string_literal: true

module Api
  module V2
    class NotificationsController < Api::BaseController
      include StatusSerializationHelper
      include NotificationHelper

      # 未読のグループを数えるときに読む通知の数の上限(unread_count の limit の上限の2倍)
      UNREAD_SCAN_LIMIT = 2_000

      before_action -> { doorkeeper_authorize! :read, :'read:notifications' }, except: %i[clear dismiss]
      before_action -> { doorkeeper_authorize! :write, :'write:notifications' }, only: %i[clear dismiss]
      before_action :require_user!

      # GET /api/v2/notifications
      # Mastodon 4.3+ grouped notifications
      def index
        group_limit = notification_limit_param

        # Mastodon v2互換: limitはグループ数を制御する
        # 十分なグループを得るために生の通知は多めに取得。読む向きは、min_id のページなら min_id の直後から古い順、
        # ほかは新しい順
        notifications = apply_notification_pagination(filtered_notifications).limit(group_limit * 5).to_a

        # ActivityPubObjectsを一括取得してN+1を回避
        activity_pub_objects = preload_activity_pub_objects(notifications)

        # ステータスの全データを一括プリロード（N+1回避）
        preload_all_status_data(activity_pub_objects.values) if activity_pub_objects.any?

        # 通知送信者のアカウント絵文字・最終投稿日もプリロード
        from_accounts = notifications.filter_map(&:from_account).uniq(&:id)
        preload_account_data(from_accounts)

        # グループのキー(Mastodonと同じ規則。grouped_types を送られたら、その種類だけをまとめる)
        @group_keys = NotificationGrouping.new(current_user, grouped_types: params[:grouped_types]).keys_for(notifications)

        # 読み進めた先のページとの境を決めてから、境までの通知だけでグループを作る。切り詰めるときは、境の先の通知を
        # 先のページで数えるので、件数とサンプルが二重にならない
        boundary, cut = page_boundary(notifications, activity_pub_objects, group_limit)
        page_notifications = notifications_up_to(notifications, boundary, cut)
        groups = build_notification_groups(page_notifications, activity_pub_objects)

        # Linkヘッダーを設定（グループのIDに基づく）
        if min_id_page?
          add_v2_min_id_page_headers(page_notifications, group_limit)
        else
          add_v2_pagination_headers(groups[:groups], group_limit, boundary)
        end

        render json: {
          accounts: groups[:accounts].values,
          statuses: groups[:statuses].values,
          notification_groups: groups[:groups]
        }
      end

      # GET /api/v2/notifications/:group_key
      # グループを1つ、一覧と同じ形(accounts・statuses・notification_groups)で返す(Mastodonと同じ)
      def show
        notifications = group_notifications.includes(from_account: { avatar_attachment: :blob, header_attachment: :blob })
                                           .recent.to_a
        activity_pub_objects = preload_activity_pub_objects(notifications)
        preload_all_status_data(activity_pub_objects.values) if activity_pub_objects.any?
        @group_keys = notifications.to_h { |notification| [notification.id, params[:group_key]] }
        groups = build_notification_groups(notifications, activity_pub_objects)
        return render_not_found('Notification group') if groups[:groups].empty?

        render json: { accounts: groups[:accounts].values, statuses: groups[:statuses].values, notification_groups: groups[:groups] }
      end

      # GET /api/v2/notifications/:group_key/accounts
      # グループの通知の送り主を、通知の新しい順に返す(Mastodonの Api::V2::Notifications::AccountsController と同じ)。
      # 件数の既定は40、上限はMastodonの80の2倍
      def accounts
        limit = params[:limit].blank? ? 40 : params[:limit].to_i.abs.clamp(1, 160)
        scope = group_notifications.includes(from_account: { avatar_attachment: :blob, header_attachment: :blob }).order(id: :desc)
        scope = scope.where(id: ...params[:max_id].to_i) if params[:max_id].present?
        scope = scope.where(id: (params[:since_id].to_i + 1)..) if params[:since_id].present?
        page = scope.limit(limit).to_a

        set_group_accounts_link(page, limit)
        accounts = page.map(&:from_account)
        preload_account_emojis(accounts.uniq(&:id))
        preload_last_status_at(accounts.map(&:id).uniq)
        render json: accounts.map { |account| serialized_account(account) }
      end

      # POST /api/v2/notifications/:group_key/dismiss
      # 既読位置(マーカー)の通知を消したときは、v1と同じくマーカーを移す
      def dismiss
        group_notifications.destroy_all
        repoint_notifications_marker!

        render_empty
      end

      # POST /api/v2/notifications/clear
      def clear
        clear_notifications!
        render_empty
      end

      # GET /api/v2/notifications/unread_count
      # 既読位置より新しい通知を、一覧と同じグループの数で数える(Mastodonの v2 と同じ。同じ投稿への
      # お気に入りがまとまっていれば1つ)。読む通知は UNREAD_SCAN_LIMIT 件まで
      def unread_count
        notifications = unread_notifications.select(:id, :notification_type, :activity_type, :activity_id, :created_at, :filtered)
                                            .order(id: :desc).limit(UNREAD_SCAN_LIMIT).to_a
        group_keys = NotificationGrouping.new(current_user, grouped_types: params[:grouped_types]).keys_for(notifications)
        render json: { count: [group_keys.values.uniq.size, unread_count_limit].min }
      end

      private

      # 読み進めた先のページとの境と、グループを切り詰めるか。通知は読んだ向き(新しい順。min_id のページは古い順)に
      # 渡す。グループがlimitを超えるなら、残す最後のグループの、最初に読んだ通知が境になる(Mastodonと同じ)。
      # 超えなくても、読んだ通知が窓いっぱい(limit×5件)なら続きがあるので、最後に読んだ通知を境にする。
      # 直列化する前に、グループのキーだけで決める
      def page_boundary(notifications, activity_pub_objects, limit)
        first_ids = {}
        notifications.each do |notification|
          status = resolve_notification_status(notification, activity_pub_objects)
          next if unlisted_notification?(notification, status, activity_pub_objects)

          key = build_group_key(notification, status)
          next if first_ids.key?(key)
          return [first_ids.values.last, true] if first_ids.size == limit

          first_ids[key] = notification.id.to_s
        end
        return [notifications.last.id.to_s, false] if notifications.any? && notifications.size >= limit * 5

        [nil, false]
      end

      # このページに入れる通知を、新しい順で返す。切り詰めるときは、読んだ向きで境までを残す
      def notifications_up_to(notifications, boundary, cut)
        return cut ? notifications.select { |n| n.id >= boundary.to_i } : notifications unless min_id_page?

        (cut ? notifications.select { |n| n.id <= boundary.to_i } : notifications).reverse
      end

      # 一覧に出さない通知。投稿が消えているものと、hideのフィルタに一致した投稿についてのもの
      def unlisted_notification?(notification, status, activity_pub_objects)
        deleted_status_notification?(notification, status) || filtered_out_notification?(notification, activity_pub_objects)
      end

      # 投稿についての通知で、その投稿が消えているもの
      def deleted_status_notification?(notification, status)
        status_notification?(notification) && notification.activity_type == 'ActivityPubObject' && status.nil?
      end

      def add_v2_pagination_headers(groups, limit, next_max_id)
        return if groups.empty? && next_max_id.nil?

        links = []
        filters = v2_notification_filter_params(limit)

        links << "<#{api_v2_notifications_url(**filters, max_id: next_max_id)}>; rel=\"next\"" if next_max_id

        # 新しい側(prev)は、返したものがあればいつも付ける(Mastodonと同じ)
        links << "<#{api_v2_notifications_url(**filters, min_id: groups.first[:page_max_id])}>; rel=\"prev\"" if groups.any?

        response.headers['Link'] = links.join(', ') if links.any?
      end

      # min_id のページのLink。新しい側(prev)は読んだ中で最も新しい通知の直後から、古い側(next)は最も古い通知の
      # 手前から(Mastodonと同じ。min_id より古い側には続きがあるので、next もいつも付ける)
      def add_v2_min_id_page_headers(page_notifications, limit)
        return if page_notifications.empty?

        filters = v2_notification_filter_params(limit)
        response.headers['Link'] = [
          "<#{api_v2_notifications_url(**filters, max_id: page_notifications.last.id)}>; rel=\"next\"",
          "<#{api_v2_notifications_url(**filters, min_id: page_notifications.first.id)}>; rel=\"prev\""
        ].join(', ')
      end

      # 次・前のページのURLに引き継ぐ絞り込み(Mastodonの v2 の pagination_params と同じ)
      def v2_notification_filter_params(limit)
        {
          limit: limit,
          types: Array(params[:types]).map(&:to_s).presence,
          exclude_types: Array(params[:exclude_types] || params[:excludeTypes]).map(&:to_s).presence,
          grouped_types: Array(params[:grouped_types]).map(&:to_s).presence,
          include_filtered: (true if include_filtered?),
          supported_types: Array(params[:supported_types]).map(&:to_s).presence
        }.compact
      end

      def filtered_notifications
        exclude_types = params[:exclude_types] || params[:excludeTypes]

        base = current_user.notifications.includes(from_account: { avatar_attachment: :blob, header_attachment: :blob })
        base = base.where(notification_type: params[:types]) if params[:types].present?
        base = base.where.not(notification_type: exclude_types) if exclude_types.present?
        without_filtered_notifications(base)
      end

      def build_notification_groups(notifications, activity_pub_objects)
        accounts = {}
        statuses = {}
        groups = []
        group_map = {}

        notifications.each do |notification|
          from_account = notification.from_account
          status = resolve_notification_status(notification, activity_pub_objects)

          # 投稿が消えている通知と、フィルタで隠す通知は出さない
          next if unlisted_notification?(notification, status, activity_pub_objects)

          accounts[from_account.id.to_s] = serialized_account(from_account) unless accounts.key?(from_account.id.to_s)
          statuses[status.id.to_s] = serialized_status(status) if status && !statuses.key?(status.id.to_s)

          group_key = build_group_key(notification, status)
          accumulate_group({ map: group_map, list: groups }, group_key, notification, from_account, status)
        end

        { accounts: accounts, statuses: statuses, groups: groups }
      end

      def resolve_notification_status(notification, activity_pub_objects)
        return unless notification.activity_type == 'ActivityPubObject' && status_notification?(notification)

        activity_pub_objects[notification.activity_id]
      end

      def accumulate_group(result, group_key, notification, from_account, status)
        if result[:map].key?(group_key)
          update_existing_group(result[:map][group_key], notification, from_account)
        else
          group = create_new_group(group_key, notification, from_account, status)
          result[:map][group_key] = group
          result[:list] << group
        end
      end

      def update_existing_group(group, notification, from_account)
        account_id = from_account.id.to_s
        group[:sample_account_ids] << account_id unless group[:sample_account_ids].include?(account_id)
        group[:notifications_count] += 1
        # 通知は新しい順に来るので、時刻は最初(最新)の通知のものを保ち、page_min_idを下げていく
        group[:page_max_id] = notification.id.to_s if notification.id > group[:page_max_id].to_i
        group[:page_min_id] = notification.id.to_s if notification.id < group[:page_min_id].to_i
      end

      def create_new_group(group_key, notification, from_account, status)
        {
          group_key: group_key,
          notifications_count: 1,
          type: notification.notification_type,
          most_recent_notification_id: notification.id.to_s,
          page_min_id: notification.id.to_s,
          page_max_id: notification.id.to_s,
          latest_page_notification_at: notification.created_at.iso8601,
          sample_account_ids: [from_account.id.to_s],
          status_id: status&.id&.to_s
        }.merge(collection_notification_attributes(notification))
      end

      # 通知のグループのキー。index・show で先に決めたもの(NotificationGrouping)
      def build_group_key(notification, _status)
        @group_keys.fetch(notification.id) { "ungrouped-#{notification.id}" }
      end

      # グループのキーに当たる、このアカウントの通知
      def group_notifications
        NotificationGrouping.scope_for(current_user.notifications, params[:group_key])
      end

      # 送り主の一覧の、次のページ(max_id)と新しい側(since_id)のLink。次は件数ちょうどまで読めたときだけ付ける
      def set_group_accounts_link(page, limit)
        return if page.empty?

        links = []
        links << %(<#{group_accounts_page_url(max_id: page.last.id, limit: limit)}>; rel="next") if page.size == limit
        links << %(<#{group_accounts_page_url(since_id: page.first.id, limit: limit)}>; rel="prev")
        response.headers['Link'] = links.join(', ')
      end

      def group_accounts_page_url(cursor)
        "#{request.base_url}#{request.path}?#{cursor.to_query}"
      end
    end
  end
end
