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

  # アップロードされたファイルか。ファイルの代わりに文字列などが来たら、ファイルが無いものとして扱う
  def uploaded_file?(file)
    file.respond_to?(:original_filename)
  end

  # 受け付けられないファイル(形式・大きさ)、読めない画像・動画、保存できない内容は、理由を返す(422。
  # Mastodonの Api::V2::MediaController も、読めないファイルは422)。それ以外(保存先の障害やこちらの不具合)は、
  # 例外の文を返さずにログに残し、500にする(Mastodonと同じく、処理の失敗は500)
  def render_media_creation_error(error)
    case error
    when MediaAttachmentCreationService::UnacceptableFile, UploadedMediaSanitizer::Error then render_error(error.message)
    when ActiveRecord::RecordInvalid then render_validation_error(error.record)
    else
      Rails.logger.error "💥 Media upload failed: #{error.class}: #{error.message}"
      Rails.logger.error error.backtrace.first(5).join("\n") if error.backtrace
      render_error('Error processing uploaded media', :internal_server_error)
    end
  end
end
