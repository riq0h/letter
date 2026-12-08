# frozen_string_literal: true

module Api
  module V1
    class DomainBlocksController < Api::BaseController
      include ApiPagination

      # Mastodonの Api::V1::DomainBlocksController::BLOCK_LIMIT と同じ
      DEFAULT_DOMAIN_BLOCKS_LIMIT = 100

      before_action -> { doorkeeper_authorize! :follow, :read, :'read:blocks' }, only: [:index]
      before_action -> { doorkeeper_authorize! :follow, :write, :'write:blocks' }, except: [:index]
      before_action :require_user!
      after_action :insert_pagination_headers, only: [:index]

      # GET /api/v1/domain_blocks
      def index
        domain_blocks = paginate_by_id(current_user.domain_blocks, limit_param(DEFAULT_DOMAIN_BLOCKS_LIMIT))
        render json: domain_blocks.map(&:domain)
      end

      # POST /api/v1/domain_blocks
      def create
        domain = normalized_domain_param
        return render_validation_failed('Domain parameter is required') if domain.blank?

        create_domain_block(domain)
      end

      def normalized_domain_param
        DomainBlock.normalize_domain_name(params[:domain])
      end

      def create_domain_block(domain)
        current_user.domain_blocks.find_or_create_by!(domain: domain)
        # ブロックしたサーバの相手からの通知も消す(Mastodonと同じ)。ハンドルのドメインか id のホストが当たる相手。
        # 絞り込んだ通知のリクエストと、受け入れの記録も消す
        blocked = Actor.covered_by_domain_block(domain)
        Notification.where(account: current_user, from_account: blocked).delete_all
        NotificationRequest.forget_senders!(current_user, blocked)
        render json: {}, status: :created
      rescue ActiveRecord::RecordInvalid => e
        render_validation_error(e.record)
      rescue StandardError => e
        Rails.logger.error "Domain block creation failed: #{e.message}"
        render_operation_failed('Block domain')
      end

      # DELETE /api/v1/domain_blocks
      # ブロックしていないドメインでも、空の応答を返す(Mastodonの Api::V1::DomainBlocksController#destroy と同じ)
      def destroy
        domain = normalized_domain_param
        return render_validation_failed('Domain parameter is required') if domain.blank?

        current_user.domain_blocks.find_by(domain: domain)&.destroy
        render json: {}
      end
    end
  end
end
