# frozen_string_literal: true

module Api
  module V1
    module DomainBlocks
      # GET /api/v1/domain_blocks/preview?domain=…
      # ドメインをブロックすると外れる、承認済みのフォローとフォロワーの数(Mastodonの
      # Api::V1::DomainBlocks::PreviewsController と同じ)。数えるのは AfterDomainBlockJob が外すのと同じ、
      # ハンドルのドメインか id のホストがそのドメインのアカウント
      class PreviewsController < Api::BaseController
        before_action -> { doorkeeper_authorize! :follow, :write, :'write:blocks' }
        before_action :require_user!

        def show
          accounts = Actor.covered_by_domain_block(DomainBlock.normalize_domain_name(params[:domain])).select(:id)

          render json: {
            following_count: current_user.follows.where(accepted: true, target_actor_id: accounts).count,
            followers_count: Follow.where(target_actor: current_user, accepted: true, actor_id: accounts).count
          }
        end
      end
    end
  end
end
