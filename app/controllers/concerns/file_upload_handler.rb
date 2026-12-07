# frozen_string_literal: true

module FileUploadHandler
  extend ActiveSupport::Concern

  # アバター・ヘッダーとして受け付ける画像(Mastodonの AVATAR_IMAGE_MIME_TYPES・HEADER_IMAGE_MIME_TYPES と同じ)
  PROFILE_IMAGE_TYPES = %w[image/jpeg image/png image/gif image/webp].freeze
  # 大きさの上限。Mastodonはどちらも8MB。その2倍にする
  PROFILE_IMAGE_SIZE_LIMITS = { avatar: 16.megabytes, header: 16.megabytes }.freeze
  # 新しい投稿の既定の公開範囲にできるもの(Mastodonの UserSettings の default_privacy と同じ)
  DEFAULT_PRIVACY_SETTINGS = %w[public unlisted private].freeze

  private

  # 送られたアバター・ヘッダーを確かめる。形式か大きさが合わなければ、何も変えずに422を返す(Mastodonと同じ)。
  # 画像を付けるのは、ほかの項目を保存できた後(update_account_attributes)。項目の保存に失敗したときに、
  # 画像だけが変わらないようにする
  def process_file_uploads
    @profile_image_uploads = {}
    PROFILE_IMAGE_SIZE_LIMITS.each do |kind, limit|
      file = params[kind]
      next if file.blank?

      error = profile_image_error(kind, file, limit)
      return render_validation_failed("Validation failed: #{error}") if error

      @profile_image_uploads[kind] = file
    end
  end

  def profile_image_error(kind, file, limit)
    name = kind.to_s.capitalize
    # Marcel gemを使って実際のファイル内容からMIMEタイプを判定
    return "#{name} must be a JPEG, PNG, GIF or WebP image" unless file.respond_to?(:tempfile) &&
                                                                   PROFILE_IMAGE_TYPES.include?(Marcel::MimeType.for(file))

    return "#{name} must be smaller than #{limit / 1.megabyte} MB" if file.size > limit

    "#{name} could not be processed" unless readable_image?(file)
  end

  # libvipsが画像として開けるか(ヘッダだけを読む)。開けない画像は、向きを直してメタデータを外す処理ができない
  def readable_image?(file)
    Vips::Image.new_from_file(file.tempfile.path)
    true
  rescue Vips::Error
    false
  end

  # 確かめたアバター・ヘッダーを付ける。画像の処理とプロフィールの更新の配信はActorImageProcessorが行う
  def attach_profile_images
    @profile_image_uploads&.each do |kind, file|
      if kind == :avatar
        current_user.attach_avatar_with_folder(io: file.tempfile, filename: file.original_filename, content_type: file.content_type)
      else
        ActorImageProcessor.new(current_user)
                           .attach_header_with_folder(io: file.tempfile, filename: file.original_filename, content_type: file.content_type)
      end
      Rails.logger.info "#{kind.to_s.capitalize} uploaded for #{current_user.username} via ActorImageProcessor"
    end
  end

  def update_account_attributes
    # アバター・ヘッダーが受け付けられなかったときは、すでに422を返している
    return if performed?

    update_posting_defaults
    update_params = account_params.except(:avatar, :header, :fields_attributes, :locked, :bot)
    update_params.merge!(locked_and_bot_attributes)

    # fields_attributesをfieldsに変換
    update_params[:fields] = submitted_fields if params.key?(:fields_attributes)

    if current_user.update(update_params)
      authorize_all_follow_requests if unlocked?
      attach_profile_images
      render json: serialized_account(current_user, is_self: true)
    else
      render_account_update_errors
    end
  rescue UploadedMediaSanitizer::Error
    # 途中で壊れている画像など、書き出し直せなかったもの。元のファイルは保存しない
    render_validation_failed('Validation failed: Image could not be processed')
  end

  # 補足情報。添字をキーにしたハッシュ(fields_attributes[0][name]=…)でも、JSONの配列でもよい(Mastodonと同じ)
  def submitted_fields
    submitted = params[:fields_attributes]
    entries = if submitted.is_a?(Array) then submitted
              elsif submitted.respond_to?(:values) then submitted.values
              else []
              end
    fields = entries.filter_map do |field|
      next unless field.is_a?(ActionController::Parameters) || field.is_a?(Hash)

      { 'name' => field[:name].to_s.strip, 'value' => field[:value].to_s.strip }
    end
    # すべて消したときは空にする(設定画面は、空のときに入力欄を1行出す)
    fields.select { |field| field['name'].present? || field['value'].present? }.presence&.to_json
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

  # 新しい投稿の既定値(source[privacy]・source[sensitive]・source[language]・source[quote_policy])。
  # 送られた項目のうち、使える値のものだけを変える(Mastodonの CredentialsController#user_params と同じ項目)。
  # 投稿の作成・source・/api/v1/preferences は、この設定を読む
  def update_posting_defaults
    source = params[:source]
    return unless source.respond_to?(:key?)

    defaults = {
      'posting:default:visibility' => (source[:privacy] if DEFAULT_PRIVACY_SETTINGS.include?(source[:privacy])),
      'posting:default:sensitive' => ActiveModel::Type::Boolean.new.cast(source[:sensitive]),
      'posting:default:language' => (ActivityPubLanguage.from_client(source[:language]) if source[:language].present?),
      'posting:default:quote_policy' => (source[:quote_policy] if QuotePolicy::SETTINGS.include?(source[:quote_policy]))
    }.compact
    return if defaults.empty?

    current_user.update!(settings: (current_user.settings || {}).merge(defaults))
  end

  def render_account_update_errors
    errors = current_user.errors.full_messages
    Rails.logger.error "Account update failed: #{errors}"
    render_validation_failed_with_details('Update failed', errors)
  end
end
