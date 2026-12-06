# frozen_string_literal: true

require 'blurhash'

module Api
  module V1
    class MediaController < Api::BaseController
      include MediaSerializer
      include MediaAttachmentCreation

      before_action -> { doorkeeper_authorize! :write, :'write:media' }
      before_action :require_user!

      # GET /api/v1/media/:id
      def show
        media_attachment = unattached_media_attachments.find(params[:id])
        render json: serialized_media_attachment(media_attachment)
      rescue ActiveRecord::RecordNotFound
        render_not_found('Media')
      end

      # POST /api/v1/media
      def create
        return render_authentication_required unless current_user

        file = params[:file]
        return render_missing_parameter('File') unless file

        begin
          media_attachment = create_media_attachment(file)
          render json: serialized_media_attachment(media_attachment), status: :created
        rescue ActiveRecord::RecordInvalid => e
          Rails.logger.error "Media upload validation failed: #{e.message}"
          render_validation_error(e.record)
        rescue StandardError => e
          Rails.logger.error "Media upload failed: #{e.message}"
          render_error(e.message)
        end
      end

      # PUT /api/v1/media/:id
      # 投稿に付いた添付の代替テキストは、投稿の編集(media_attributes)で変える。そちらは相手のサーバへUpdateが届く
      def update
        media_attachment = unattached_media_attachments.find(params[:id])

        if media_attachment.update(media_update_params)
          render json: serialized_media_attachment(media_attachment)
        else
          render_validation_error(media_attachment)
        end
      rescue ActiveRecord::RecordNotFound
        render_not_found('Media')
      end

      # DELETE /api/v1/media/:id
      # 投稿に付いていない添付だけを消せる。投稿に付いていれば422(Mastodon 4.4以降と同じ)
      def destroy
        media_attachment = current_user.media_attachments.find(params[:id])
        return render_validation_failed('Media attachment is currently used by a status') if media_attachment[:object_id].present?

        media_attachment.destroy
        render_empty
      end

      private

      # 表示と変更の対象は、まだ投稿に付いていない添付だけ
      # (Mastodonの Api::V1::MediaController#set_media_attachment と同じ)
      def unattached_media_attachments
        current_user.media_attachments.where(object_id: nil)
      end

      # 変えられるのは、代替テキストと注目点。Mastodonの thumbnail(サムネイルの差し替え)には対応していない
      def media_update_params
        params.permit(:description, :focus)
      end

      # メディアメタデータ構築メソッドは MediaSerializer から継承
    end
  end
end
