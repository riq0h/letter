# frozen_string_literal: true

module Api
  module V1
    module Notifications
      # 通知の受け取りの方針(Mastodon 4.3以降のAPI)の v1 の形。送り主の種類ごとに、絞り込むか(filter_〜)を
      # 真偽値で扱う。v2 で drop にした種類も true と返す。true を保存すると filter、false を保存すると accept になる
      class PoliciesController < Api::BaseController
        before_action -> { doorkeeper_authorize! :read, :'read:notifications' }, only: :show
        before_action -> { doorkeeper_authorize! :write, :'write:notifications' }, only: :update
        before_action :require_user!

        KEYS = NotificationPolicy::V1_SENDER_KINDS.map { |kind| :"filter_#{kind}" }.freeze

        # GET /api/v1/notifications/policy
        def show
          render json: policy_json(NotificationPolicy.of(current_user))
        end

        # PUT・PATCH /api/v1/notifications/policy
        # 送られた項目だけを変える
        def update
          policy = NotificationPolicy.of(current_user)
          KEYS.each do |key|
            policy.public_send(:"#{key}=", ActiveModel::Type::Boolean.new.cast(params[key]) == true) if params.key?(key)
          end
          policy.save!
          render json: policy_json(policy)
        rescue ActiveRecord::RecordNotUnique
          # 最初の保存が重なったときは、先に保存された方針に書き直す
          retry
        end

        private

        def policy_json(policy)
          KEYS.index_with { |key| policy.public_send(key) }.merge(summary: policy.summary)
        end
      end
    end
  end
end
