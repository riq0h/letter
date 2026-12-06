# frozen_string_literal: true

module MediaAttachmentCreation
  extend ActiveSupport::Concern

  private

  # 代替テキスト(description)と注目点(focus)も、アップロードと一緒に受け取る(Mastodonと同じ)
  def create_media_attachment(file, processing_status: nil)
    MediaAttachmentCreationService.new(
      user: current_user,
      description: params[:description],
      focus: params[:focus],
      processing_status: processing_status
    ).create_from_file(file)
  end
end
