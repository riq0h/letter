# frozen_string_literal: true

module Api
  module V2
    class MediaController < Api::BaseController
      include MediaSerializer
      include MediaAttachmentCreation

      before_action -> { doorkeeper_authorize! :write, :'write:media' }
      before_action :require_user!

      # POST /api/v2/media
      def create
        file = media_params[:file]
        return render_missing_parameter('File') unless uploaded_file?(file)

        media_attachment = create_media_attachment(file, processing_status: 'completed')
        render json: serialized_media_attachment(media_attachment), status: :ok
      rescue StandardError => e
        render_media_creation_error(e)
      end

      private

      def media_params
        params.permit(:file, :description)
      end

      # メディアメタデータ構築メソッドは MediaSerializer から継承
    end
  end
end
