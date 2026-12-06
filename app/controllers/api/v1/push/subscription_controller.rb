# frozen_string_literal: true

module Api
  module V1
    module Push
      class SubscriptionController < Api::BaseController
        include VapidKeyHelper

        before_action -> { doorkeeper_authorize! :push }
        before_action :require_user!
        before_action :set_subscription, only: %i[show update destroy]

        # GET /api/v1/push/subscription
        def show
          if @subscription
            render json: serialized_subscription(@subscription)
          else
            render_not_found('Push subscription')
          end
        end

        # POST /api/v1/push/subscription
        def create
          subscription_params = extract_subscription_params

          return render_validation_error('Missing required subscription data') if subscription_params.nil?

          # 同一アクセストークンの既存サブスクリプションを削除
          WebPushSubscription.where(access_token_id: doorkeeper_token.id).destroy_all

          # 同一アクターの同一エンドポイントを持つ古いサブスクリプションも削除
          # （再ログイン時にaccess_tokenが変わっても古いサブスクリプションが残る問題を防止）
          if subscription_params[:endpoint].present?
            WebPushSubscription.where(actor: current_account, endpoint: subscription_params[:endpoint]).destroy_all
          end

          @subscription = WebPushSubscription.new(
            actor: current_account,
            access_token_id: doorkeeper_token.id,
            endpoint: subscription_params[:endpoint]
          )

          @subscription.assign_attributes(
            p256dh_key: normalize_base64(subscription_params[:keys][:p256dh]),
            auth_key: normalize_base64(subscription_params[:keys][:auth]),
            data: {
              alerts: extract_alerts,
              policy: WebPushSubscription.normalize_policy(params.dig(:data, :policy))
            }.to_json
          )

          if @subscription.save

            render json: serialized_subscription(@subscription), status: :created
          else
            render_validation_error(@subscription)
          end
        end

        # PUT /api/v1/push/subscription
        def update
          if @subscription
            current_data = @subscription.data_hash
            current_data['alerts'] = extract_alerts
            current_data['policy'] = WebPushSubscription.normalize_policy(params.dig(:data, :policy)) if params.dig(:data, :policy).present?
            @subscription.data_hash = current_data

            retries = 0
            begin
              if @subscription.save
                render json: serialized_subscription(@subscription)
              else
                render_validation_error(@subscription)
              end
            rescue ActiveRecord::StatementInvalid => e
              raise unless e.message.include?('database is locked') && retries < 2

              retries += 1
              sleep(0.1 * retries)
              retry
            end
          else
            render_not_found('Push subscription')
          end
        end

        # DELETE /api/v1/push/subscription
        # このトークンの購読を消す。購読が無くても成功を返す(Mastodonと同じ。ログアウトのたびに呼ぶクライアントがある)
        def destroy
          WebPushSubscription.where(access_token_id: doorkeeper_token.id).destroy_all
          render_empty
        end

        private

        def set_subscription
          @subscription = WebPushSubscription.find_by(access_token_id: doorkeeper_token.id)
        end

        def extract_subscription_params
          subscription_data = params[:subscription]
          return nil unless subscription_data&.dig(:endpoint) && subscription_data[:keys]

          {
            endpoint: subscription_data[:endpoint],
            keys: {
              p256dh: subscription_data[:keys][:p256dh],
              auth: subscription_data[:keys][:auth]
            }
          }
        end

        # 送ってきた種類だけを記録する。送ってこなかった種類は送らない(Mastodonと同じ)
        def extract_alerts
          alerts_params = params.dig(:data, :alerts) || {}

          # Phanpy互換性のためのキー変換
          converted_alerts = {}
          alerts_params.each do |key, value|
            case key.to_s
            when 'followRequest'
              converted_alerts['follow_request'] = value
            when 'admin'
              next
            else
              converted_alerts[key.to_s] = value
            end
          end

          # 管理者アラートのネスト構造を処理
          admin_alerts = alerts_params[:admin] || {}
          converted_alerts['admin.sign_up'] = admin_alerts[:sign_up] if admin_alerts.key?(:sign_up)
          converted_alerts['admin.report'] = admin_alerts[:report] if admin_alerts.key?(:report)

          converted_alerts.transform_values { |value| WebPushSubscription.alert_enabled?(value) }
        end

        def serialized_subscription(subscription)
          {
            id: subscription.id.to_s,
            endpoint: subscription.endpoint,
            # 通知はいつも従来の形式(aesgcm)で暗号化して送る。RFC 8291の形式(aes128gcm)は送らないので、
            # クライアントが standard を求めても false と返す(Mastodonの WebPushSubscription の standard)
            standard: false,
            alerts: subscription.alerts,
            server_key: vapid_public_key,
            policy: subscription.policy,
            expires_at: subscription.expires_at.iso8601,
            days_until_expiry: subscription.days_until_expiry
          }
        end

        def normalize_base64(key)
          return key if key.blank?

          # URL-safe Base64 を標準 Base64 に変換
          standard_key = key.tr('-_', '+/')

          # パディングを追加
          case standard_key.length % 4
          when 2
            "#{standard_key}=="
          when 3
            "#{standard_key}="
          else
            standard_key
          end
        end
      end
    end
  end
end
