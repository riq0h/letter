# frozen_string_literal: true

# 投稿・フォローを消すときに、それを指す通知を消す(Notification.where(activity_type:, activity_id:))ための索引
class AddActivityIndexToNotifications < ActiveRecord::Migration[8.0]
  INDEX_NAME = 'index_notifications_on_activity_type_and_activity_id'

  def up
    return unless table_exists?(:notifications)
    return if index_name_exists?(:notifications, INDEX_NAME)

    add_index :notifications, %i[activity_type activity_id], name: INDEX_NAME
  end

  def down
    return unless table_exists?(:notifications)
    return unless index_name_exists?(:notifications, INDEX_NAME)

    remove_index :notifications, name: INDEX_NAME
  end
end
