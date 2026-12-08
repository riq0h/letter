# frozen_string_literal: true

module NotificationHelper
  extend ActiveSupport::Concern
  include CollectionSerializer

  # 通知の種類を知らないクライアントに示す代わりの文(Mastodonの notification_fallbacks)。title・summary はHTML
  FALLBACK_TITLES = {
    'added_to_collection' => '%<name>s さんがあなたをコレクションに加えました',
    'collection_update' => '%<name>s さんが、あなたの載っているコレクションを編集しました'
  }.freeze
  FALLBACK_SUMMARY = 'このアプリはコレクションの通知に対応していません。<a href="%<url>s">コレクションのページ</a>で確かめられます。'

  private

  def status_notification?(notification)
    %w[mention reblog favourite status update quoted_update poll quote].include?(notification.notification_type)
  end

  # Mastodon APIのNotification(v1)。投稿はpreload_activity_pub_objectsで読み込んだものから引く
  def notification_json_with_preloaded(notification, activity_pub_objects)
    status = if status_notification?(notification) && notification.activity_type == 'ActivityPubObject'
               activity_pub_objects[notification.activity_id]
             end

    json = {
      id: notification.id.to_s,
      type: notification.notification_type,
      created_at: notification.created_at.iso8601,
      account: serialized_account(notification.from_account),
      status: status ? serialized_status(status) : nil
    }.merge(collection_notification_attributes(notification))
    # 方針で絞り込まれた通知にだけ付ける(Mastodonと同じ)
    json[:filtered] = true if notification.filtered?
    json
  end

  # コレクションについての通知に載せる、コレクション(collection)と代わりの文(fallback)
  # (Mastodonの REST::NotificationSerializer・NotificationGroupSerializer と同じ)
  def collection_notification_attributes(notification)
    return {} unless Notification::COLLECTION_TYPES.include?(notification.notification_type)

    collection = notification.target_collection
    attributes = { collection: collection && serialized_collection(collection) }
    attributes[:fallback] = notification_fallback(notification, collection) if needs_fallback?(notification, collection)
    attributes
  end

  # クライアントが知っている種類を送ってきて(supported_types[])、その中にこの種類が無いときだけ、代わりの文を
  # 付ける(Mastodonの NotificationFallbackConcern#needs_fallback? と同じ)。letterが作る通知のうち、
  # すべてのクライアントが知っているとは限らない種類(baseline でないもの)は、コレクションの2つだけ
  def needs_fallback?(notification, collection)
    supported = supported_notification_types
    !supported.nil? && supported.exclude?(notification.notification_type) && collection.present?
  end

  # クライアントが知っている通知の種類。送られてこなければnil(ストリーミングにも付けない。Mastodonと同じ)
  def supported_notification_types
    return unless respond_to?(:params, true) && params.key?(:supported_types)

    Array(params[:supported_types]).map(&:to_s)
  end

  def notification_fallback(notification, collection)
    {
      title: format(FALLBACK_TITLES.fetch(notification.notification_type), name: mention_link_html(notification.from_account)),
      summary: format(FALLBACK_SUMMARY, url: ERB::Util.html_escape(collection.url)),
      description: nil
    }
  end

  # 方針で絞り込まれた通知(filtered)は、一覧と未読数に入れない。include_filtered を付けたときと、送り主を指定したとき
  # (リクエストの中身を見る画面が使う)は入れる(Mastodonの Notification.browserable と同じ)
  def without_filtered_notifications(notifications, account_id: nil)
    return notifications if include_filtered? || account_id.present?

    notifications.unfiltered
  end

  def include_filtered?
    ActiveModel::Type::Boolean.new.cast(params[:include_filtered] || params[:includeFiltered]) == true
  end

  # 送り主へのリンク(Mastodonの TextFormatter.link_to_mention と同じ形)
  def mention_link_html(account)
    url = ERB::Util.html_escape(account.public_url || account.ap_id)
    %(<span class="h-card" translate="no"><a href="#{url}" class="u-url mention">@<span>#{ERB::Util.html_escape(account.username)}</span></a></span>)
  end

  # hideのフィルタ(通知の文脈)に一致した投稿についての通知か
  def filtered_out_notification?(notification, activity_pub_objects)
    return false if status_filter_matcher.empty?
    return false unless status_notification?(notification) && notification.activity_type == 'ActivityPubObject'

    status_filter_matcher.hidden?(activity_pub_objects[notification.activity_id], 'notifications')
  end

  def preload_activity_pub_objects(notifications)
    object_ids = notifications.filter_map do |notification|
      notification.activity_id if notification.activity_type == 'ActivityPubObject'
    end

    return {} if object_ids.empty?

    ActivityPubObject.where(id: object_ids)
                     .includes(ActivityPubObject::STATUS_INCLUDES)
                     .index_by { |obj| obj.id.to_s }
  end

  def notification_limit_param
    params.fetch(:limit, 40).to_i.clamp(1, 80)
  end

  # 既読位置(マーカー)より新しい通知(v1・v2の unread_count が数えるもの)
  def unread_notifications
    last_read_id = notifications_marker&.last_read_id.to_i

    scope = current_user.notifications.where('id > ?', last_read_id)
    scope = scope.where(notification_type: params[:types]) if params[:types].present?
    scope = scope.where.not(notification_type: params[:exclude_types]) if params[:exclude_types].present?
    scope = scope.where(from_account_id: params[:account_id]) if params[:account_id].present?
    without_filtered_notifications(scope, account_id: params[:account_id])
  end

  # unread_count が数える上限(limit)。既定・上限は1000
  def unread_count_limit
    (params[:limit] || 1000).to_i.clamp(1, 1000)
  end

  def notifications_marker
    current_user.markers.for_timeline('notifications').first
  end

  # 通知をすべて消し、既読位置(マーカー)も消す(v1・v2の clear)。マーカーが消えた通知を指したまま残らないようにする。
  # 絞り込まれた通知も消えるので、そのリクエストも消す
  def clear_notifications!
    current_user.notifications.delete_all
    current_user.notification_requests.delete_all
    current_user.markers.for_timeline('notifications').destroy_all
  end

  # 通知を消した後に、既読位置(マーカー)が消えた通知を指していれば、残っている中で直前の通知へ移す。
  # 直前の通知が無ければマーカーを消す(v1・v2の dismiss)。Moshidonは一覧の中からマーカーと同じIDの
  # 通知を探すので、消えた通知を指したままだと、1ページの件数を未読数として表示する。
  # 移す先は一覧に出る通知に限る(絞り込まれた通知は一覧に出ない)
  def repoint_notifications_marker!
    marker = notifications_marker
    return if marker&.last_read_id.blank?
    return if current_user.notifications.exists?(id: marker.last_read_id)

    older = current_user.notifications.unfiltered.where(id: ...marker.last_read_id.to_i).order(id: :desc).first
    older ? marker.update!(last_read_id: older.id.to_s) : marker.destroy
  end

  # min_id のページか。min_id は、そのIDの直後から古い順に読んで新しい順に並べ直す(Mastodonの
  # Paginable#to_a_paginated_by_id と同じ。新着が1ページを超えても、間を飛ばさない)。since_id は最新から読む
  def min_id_page?
    (params[:min_id] || params[:minId]).present?
  end

  # IDの範囲を絞り、読む向きに並べる(min_id のページは古い順、ほかは新しい順)
  def apply_notification_pagination(notifications)
    max_id = params[:max_id] || params[:maxId]
    since_id = params[:since_id] || params[:sinceId]
    min_id = params[:min_id] || params[:minId]

    notifications = notifications.where(notifications: { id: ...max_id }) if max_id.present?
    notifications = notifications.where('notifications.id > ?', since_id) if since_id.present?
    notifications = notifications.where('notifications.id > ?', min_id) if min_id.present?
    notifications.reorder(id: min_id_page? ? :asc : :desc)
  end

  def add_notification_pagination_headers(notifications, url_method)
    return if notifications.empty?

    links = []
    newest_id = notifications.first.id
    oldest_id = notifications.last.id

    # min_id のページは、件数が少なくても min_id より古い側に続きがあるので、古い側(next)をいつも付ける
    if min_id_page? || notifications.size >= notification_limit_param
      links << "<#{send(url_method, **notification_filter_params, max_id: oldest_id)}>; rel=\"next\""
    end

    # 新しい側(prev)は、返したものがあればいつも付ける(Mastodonと同じ)
    links << "<#{send(url_method, **notification_filter_params, min_id: newest_id)}>; rel=\"prev\""

    response.headers['Link'] = links.join(', ') if links.any?
  end

  # 次・前のページのURLに引き継ぐ絞り込み(Mastodonの pagination_params と同じ)。クライアントはLinkの
  # URLをそのまま使うので、落とすとメンションだけの一覧の2ページ目から全種類の通知が混ざる
  def notification_filter_params
    {
      limit: notification_limit_param,
      types: Array(params[:types]).map(&:to_s).presence,
      exclude_types: Array(params[:exclude_types] || params[:excludeTypes]).map(&:to_s).presence,
      account_id: (params[:account_id] || params[:accountId]).presence,
      include_filtered: (true if include_filtered?),
      supported_types: Array(params[:supported_types]).map(&:to_s).presence
    }.compact
  end
end
