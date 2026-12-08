# frozen_string_literal: true

# 通知の受け取りの方針(Mastodon 4.3以降の NotificationPolicy と同じ)。送り主の種類ごとに、通知を受け取る(accept)・
# 絞り込む(filter。通知の一覧に出さず、リクエストにまとめる)・作らない(drop)を決める。
# 行が無いアカウントは、すべて accept
class NotificationPolicy < ApplicationRecord
  ACTIONS = { accept: 0, filter: 1, drop: 2 }.freeze
  # 送り主の種類。フォローしていない相手・フォロワーでない相手・新しいアカウント・返信でない非公開のメンション・
  # 制限されたアカウント・bot
  SENDER_KINDS = %i[not_following not_followers new_accounts private_mentions limited_accounts bots].freeze
  # v1 のAPI(filter_〜 の真偽値)で扱う種類
  V1_SENDER_KINDS = %i[not_following not_followers new_accounts private_mentions bots].freeze

  belongs_to :account, class_name: 'Actor'

  SENDER_KINDS.each { |kind| enum :"for_#{kind}", ACTIONS, suffix: kind, validate: true }

  # v1 の形。filter・drop のどちらも true と読み、true を書くと filter、false を書くと accept になる
  V1_SENDER_KINDS.each do |kind|
    define_method(:"filter_#{kind}") { !public_send(:"accept_#{kind}?") }
    define_method(:"filter_#{kind}=") { |value| public_send(:"for_#{kind}=", value ? :filter : :accept) }
  end

  def self.of(account)
    find_or_initialize_by(account: account)
  end

  # すべて accept か(絞り込みの判定をしなくてよい)
  def accept_all?
    SENDER_KINDS.all? { |kind| public_send(:"accept_#{kind}?") }
  end

  # 待っているリクエストの数と、その通知の数
  def summary
    requests, notifications = NotificationRequest.where(account_id: account_id)
                                                 .pick(Arel.sql('COUNT(*), COALESCE(SUM(notifications_count), 0)'))
    { pending_requests_count: requests.to_i, pending_notifications_count: notifications.to_i }
  end
end
