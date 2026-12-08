# frozen_string_literal: true

# リクエストを受け入れた送り主(Mastodonの NotificationPermission と同じ)。この相手からの通知は、方針に当たっても
# 絞り込まず、作らないこともしない
class NotificationPermission < ApplicationRecord
  belongs_to :account, class_name: 'Actor'
  belongs_to :from_account, class_name: 'Actor'

  def self.grant!(account, from_account)
    find_or_create_by!(account: account, from_account: from_account)
  rescue ActiveRecord::RecordNotUnique
    find_by!(account: account, from_account: from_account)
  end
end
