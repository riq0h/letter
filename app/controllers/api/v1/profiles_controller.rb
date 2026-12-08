# frozen_string_literal: true

module Api
  module V1
    # 自分のプロフィールの編集(MastodonのApi::V1::ProfilesControllerと、Api::V1::Profile以下の
    # AvatarsController・HeadersControllerに当たる)
    class ProfilesController < Api::BaseController
      include ProfileSerializer
      include FileUploadHandler

      before_action -> { doorkeeper_authorize! :profile, :read, :'read:accounts' }, only: [:show]
      before_action -> { doorkeeper_authorize! :write, :'write:accounts' }, except: [:show]
      before_action :require_user!

      # GET /api/v1/profile
      def show
        render json: serialized_profile(current_user)
      end

      # PATCH・PUT /api/v1/profile
      # 受け取る項目は update_credentials と同じに、プロフィールのタブの設定(show_media・show_media_replies・
      # show_featured)を足したもの。新しい投稿の既定値(source[...])は受け取らない(Mastodonと同じ)
      def update
        process_file_uploads
        update_account_attributes(posting_defaults: false, profile_tabs: true) { serialized_profile(current_user) }
      end

      # DELETE /api/v1/profile/avatar
      # 画像が無くても成功を返す。応答は CredentialAccount(Mastodonと同じ)
      def destroy_avatar
        remove_profile_image(:avatar)
      end

      # DELETE /api/v1/profile/header
      def destroy_header
        remove_profile_image(:header)
      end

      private

      # 画像が無くて何も変わらなくても、プロフィールの更新を配る(Mastodonと同じ)
      def remove_profile_image(kind)
        ActorImageProcessor.new(current_user).remove_image(kind)
        ActorActivityDistributor.new(current_user).distribute_saved_profile
        render json: serialized_account(current_user, is_self: true)
      end
    end
  end
end
