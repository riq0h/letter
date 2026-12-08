# frozen_string_literal: true

# グループにした通知(GET /api/v2/notifications)のグループのキー。規則はMastodonの Notification::Groups と同じ:
# - まとめるのは favourite・reblog(同じ投稿ごと)と follow だけ。ほかの通知は1件ずつ "ungrouped-通知のID"
# - グループは、その最初の通知から GROUP_SPAN_HOURS 時間以内の通知までで、過ぎたら次の通知から新しいグループにする
# - キーは「種類-投稿のID-最初の通知の時」(follow は投稿のIDなし)。時は UNIX時間を1時間で割った数
# Mastodonは通知を作るときにキーを保存するが、letterは読むときに、同じ投稿(follow は同じ種類)の通知を
# 古い順にたどって決める。キーには最初の時が入るので、キーから同じグループの通知を引ける(scope_for)。
# 方針で絞り込まれた通知(filtered)は、Mastodonと同じくグループに入れない
class NotificationGrouping
  GROUPABLE_TYPES = %w[favourite reblog follow].freeze
  # 1つのグループにまとめる時間。Mastodonは12時間。その2倍
  GROUP_SPAN_HOURS = 24
  STATUS_KEY = /\A(favourite|reblog)-(.+)-(\d+)\z/
  FOLLOW_KEY = /\Afollow-(\d+)\z/
  UNGROUPED_KEY = /\Aungrouped-(\d+)\z/

  # grouped_types を渡すと、その種類だけをまとめる(Mastodonの grouped_types と同じ)
  def initialize(account, grouped_types: nil)
    @account = account
    types = Array(grouped_types).map(&:to_s)
    @groupable_types = types.empty? ? GROUPABLE_TYPES : GROUPABLE_TYPES & types
  end

  # 通知ごとのキー({ 通知のID => キー })
  def keys_for(notifications)
    keys = notifications.to_h { |notification| [notification.id, "ungrouped-#{notification.id}"] }
    groupable = notifications.select { |notification| groupable?(notification) }
    return keys if groupable.empty?

    starts = group_starts(groupable)
    groupable.each { |notification| keys[notification.id] = "#{prefix_of(notification)}-#{starts[notification.id]}" }
    keys
  end

  # キーに当たる通知。どのグループにも当たらないキーなら、空
  def self.scope_for(notifications, key)
    case key.to_s
    when UNGROUPED_KEY
      notifications.where(id: Regexp.last_match(1))
    when STATUS_KEY
      type, status_id, start = Regexp.last_match.captures
      notifications.unfiltered.where(notification_type: type, activity_type: 'ActivityPubObject', activity_id: status_id,
                                     created_at: span(start))
    when FOLLOW_KEY
      notifications.unfiltered.where(notification_type: 'follow', created_at: span(Regexp.last_match(1)))
    else
      notifications.none
    end
  end

  def self.span(start_hour)
    from = Time.zone.at(start_hour.to_i * 1.hour.to_i)
    from...(from + GROUP_SPAN_HOURS.hours)
  end

  private

  def groupable?(notification)
    return false if notification.filtered?
    return false unless @groupable_types.include?(notification.notification_type)

    notification.notification_type == 'follow' || notification.activity_type == 'ActivityPubObject'
  end

  def prefix_of(notification)
    notification.notification_type == 'follow' ? 'follow' : "#{notification.notification_type}-#{notification.activity_id}"
  end

  # 各通知のグループの最初の時。同じまとまりの通知を、ページの最も新しい通知まで古い順にたどる
  def group_starts(groupable)
    newest_id = groupable.map(&:id).max
    rows = chain_rows(groupable, newest_id)
    starts = {}
    rows.group_by(&:first).each_value do |chain|
      start = nil
      chain.each do |(_, id, created_at)|
        hour = created_at.to_i / 1.hour.to_i
        start = hour if start.nil? || hour >= start + GROUP_SPAN_HOURS
        starts[id] = start
      end
    end
    starts
  end

  # [まとまりの名前, 通知のID, 作った時] を古い順に
  def chain_rows(groupable, newest_id)
    scope = @account.notifications.unfiltered.where(id: ..newest_id)
    status_types = groupable.map(&:notification_type).uniq - ['follow']
    rows = []
    if status_types.any?
      status_ids = groupable.reject { |notification| notification.notification_type == 'follow' }.map(&:activity_id).uniq
      scope.where(notification_type: status_types, activity_type: 'ActivityPubObject', activity_id: status_ids)
           .pluck(:notification_type, :activity_id, :id, :created_at)
           .each { |type, status_id, id, created_at| rows << ["#{type}-#{status_id}", id, created_at] }
    end
    if groupable.any? { |notification| notification.notification_type == 'follow' }
      scope.where(notification_type: 'follow').pluck(:id, :created_at).each { |id, created_at| rows << ['follow', id, created_at] }
    end
    rows.sort_by { |(_, id, _)| id }
  end
end
