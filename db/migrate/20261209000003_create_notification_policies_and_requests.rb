# frozen_string_literal: true

# 通知の受け取りの方針と、絞り込んだ通知のリクエスト(Mastodon 4.3以降の notification_policies・
# notification_requests・notification_permissions と、notifications.filtered にあたる)。
# - notification_policies: アカウントごとの方針。値は 0=accept・1=filter・2=drop。既定はすべて accept
# - notifications.filtered: 方針で絞り込まれ、通知の一覧・未読数・ストリーミング・プッシュ通知に出さない通知
# - notification_requests: 絞り込まれたメンション・引用を、送り主ごとにまとめたもの
# - notification_permissions: リクエストを受け入れた送り主。以後、その相手の通知は絞り込まない
class CreateNotificationPoliciesAndRequests < ActiveRecord::Migration[8.0]
  POLICY_COLUMNS = %i[for_not_following for_not_followers for_new_accounts for_private_mentions
                      for_limited_accounts for_bots].freeze

  def up
    return unless table_exists?(:actors) && table_exists?(:notifications)

    add_column :notifications, :filtered, :boolean, default: false, null: false unless column_exists?(:notifications, :filtered)
    create_policies
    create_requests
    create_permissions
  end

  def down
    drop_table :notification_permissions, if_exists: true
    drop_table :notification_requests, if_exists: true
    drop_table :notification_policies, if_exists: true
    return unless table_exists?(:notifications) && column_exists?(:notifications, :filtered)

    remove_column :notifications, :filtered
  end

  private

  def create_policies
    return if table_exists?(:notification_policies)

    create_table :notification_policies do |t|
      t.references :account, null: false, foreign_key: { to_table: :actors }, index: { unique: true }
      POLICY_COLUMNS.each { |column| t.integer column, default: 0, null: false }
      t.timestamps
    end
  end

  def create_requests
    return if table_exists?(:notification_requests)

    create_table :notification_requests do |t|
      t.references :account, null: false, foreign_key: { to_table: :actors }, index: false
      t.references :from_account, null: false, foreign_key: { to_table: :actors }
      t.string :last_status_id
      t.integer :notifications_count, default: 0, null: false
      t.timestamps
    end
    add_index :notification_requests, %i[account_id from_account_id], unique: true
  end

  def create_permissions
    return if table_exists?(:notification_permissions)

    create_table :notification_permissions do |t|
      t.references :account, null: false, foreign_key: { to_table: :actors }, index: false
      t.references :from_account, null: false, foreign_key: { to_table: :actors }
      t.timestamps
    end
    add_index :notification_permissions, %i[account_id from_account_id], unique: true
  end
end
