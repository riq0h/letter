# frozen_string_literal: true

module Api
  module V2
    module Notifications
      # 通知の受け取りの方針(Mastodon 4.3以降のAPI)。送り主の種類ごとに、受け取る("accept")・絞り込む("filter")・
      # 作らない("drop")を決める(NotificationPolicy)
      class PoliciesController < Api::BaseController
        before_action -> { doorkeeper_authorize! :read, :'read:notifications' }, only: :show
        before_action -> { doorkeeper_authorize! :write, :'write:notifications' }, only: :update
        before_action :require_user!

        KEYS = NotificationPolicy::SENDER_KINDS.map { |kind| :"for_#{kind}" }.freeze

        # GET /api/v2/notifications/policy
        def show
          render json: policy_json(NotificationPolicy.of(current_user))
        end

        # PUT・PATCH /api/v2/notifications/policy
        # 送られた項目だけを変える。accept・filter・drop のどれでもない値は断る
        def update
          policy = NotificationPolicy.of(current_user)
          KEYS.each { |key| policy.public_send(:"#{key}=", params[key].to_s) if params.key?(key) }
          policy.save!
          render json: policy_json(policy)
        rescue ActiveRecord::RecordInvalid => e
          render_validation_error(e.record)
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
