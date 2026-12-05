# frozen_string_literal: true

module FileUploadHandler
  extend ActiveSupport::Concern

  private

  def process_file_uploads
    handle_avatar_upload_active_storage if params[:avatar]
    handle_header_upload_active_storage if params[:header]
  end

  def handle_avatar_upload_active_storage
    return unless valid_upload?(params[:avatar])

    # ActorImageProcessorを使用して画像処理とプロフィール更新通知を実行
    current_user.attach_avatar_with_folder(
      io: params[:avatar].tempfile,
      filename: params[:avatar].original_filename,
      content_type: params[:avatar].content_type
    )
    Rails.logger.info "Avatar uploaded for #{current_user.username} via ActorImageProcessor"
  end

  def handle_header_upload_active_storage
    return unless valid_upload?(params[:header])

    # ActorImageProcessorのheader版メソッドを使用して画像処理とプロフィール更新通知を実行
    processor = ActorImageProcessor.new(current_user)
    processor.attach_header_with_folder(
      io: params[:header].tempfile,
      filename: params[:header].original_filename,
      content_type: params[:header].content_type
    )
    Rails.logger.info "Header uploaded for #{current_user.username} via ActorImageProcessor"
  end

  def valid_upload?(file)
    return false unless file.respond_to?(:content_type)

    allowed_types = %w[image/jpeg image/jpg image/png image/gif image/webp]
    max_size = 5.megabytes

    # Marcel gemを使って実際のファイル内容からMIMEタイプを判定
    actual_type = Marcel::MimeType.for(file)
    unless allowed_types.include?(actual_type)
      Rails.logger.warn "Unsupported file type: #{actual_type}"
      return false
    end

    if file.size > max_size
      Rails.logger.warn "File too large: #{file.size} bytes"
      return false
    end

    true
  end

  def update_account_attributes
    update_default_quote_policy
    update_params = account_params.except(:avatar, :header, :fields_attributes, :locked, :bot)
    update_params.merge!(locked_and_bot_attributes)

    # fields_attributesをfieldsに変換
    if params.key?(:fields_attributes)
      mapped_fields = params[:fields_attributes].values.map do |field|
        {
          'name' => field[:name].to_s.strip,
          'value' => field[:value].to_s.strip
        }
      end
      fields = mapped_fields.select { |field| field['name'].present? || field['value'].present? }
      # すべて消したときは空にする(設定画面は、空のときに入力欄を1行出す)
      update_params[:fields] = fields.presence&.to_json
    end

    if current_user.update(update_params)
      authorize_all_follow_requests if unlocked?
      render json: serialized_account(current_user, is_self: true)
    else
      render_account_update_errors
    end
  end

  # クライアントの locked は承認制の列に、bot はアカウントの種類(Service/Person)に保存する
  # (Mastodonの Account#bot= と同じ)。表示・連合・フォローの承認はこれらの列を見る
  def locked_and_bot_attributes
    attributes = {}
    locked = ActiveModel::Type::Boolean.new.cast(params[:locked])
    attributes[:manually_approves_followers] = locked unless locked.nil?
    bot = ActiveModel::Type::Boolean.new.cast(params[:bot])
    attributes[:actor_type] = bot ? 'Service' : 'Person' unless bot.nil?
    attributes
  end

  def unlocked?
    current_user.saved_change_to_manually_approves_followers? && !current_user.manually_approves_followers
  end

  # 承認制をやめたら、保留中のフォローリクエストをすべて承認してAcceptを送る(Mastodonと同じ)。
  # 承認したリクエストの follow_request の通知は消す。1件が失敗しても残りは承認する
  # (プロフィールは保存済みなので、ここで止まると次の保存では承認制の切り替えが起きず、残りが保留のままになる)
  def authorize_all_follow_requests
    current_user.reverse_follows.where(accepted: false).find_each do |follow|
      follow.accept!
      Notification.where(account: current_user, notification_type: 'follow_request', activity_type: 'Follow',
                         activity_id: follow.id.to_s).delete_all
    rescue StandardError => e
      Rails.logger.error "Failed to authorize follow request #{follow.id}: #{e.message}"
    end
  end

  # 新しい投稿の引用の許可設定の既定値(Mastodon 4.5のsource[quote_policy])
  def update_default_quote_policy
    quote_policy = params.dig(:source, :quote_policy)
    return unless QuotePolicy::SETTINGS.include?(quote_policy)

    current_user.update_setting('posting:default:quote_policy', quote_policy)
  end

  def render_account_update_errors
    errors = current_user.errors.full_messages
    Rails.logger.error "Account update failed: #{errors}"
    render_validation_failed_with_details('Update failed', errors)
  end
end
