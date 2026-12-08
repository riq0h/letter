# frozen_string_literal: true

module FileUploadHandler
  extend ActiveSupport::Concern

  # アバター・ヘッダーとして受け付ける画像(Mastodonの AVATAR_IMAGE_MIME_TYPES・HEADER_IMAGE_MIME_TYPES と同じ)
  PROFILE_IMAGE_TYPES = %w[image/jpeg image/png image/gif image/webp].freeze
  # 大きさの上限。Mastodonはどちらも8MB。その2倍にする
  PROFILE_IMAGE_SIZE_LIMITS = { avatar: 16.megabytes, header: 16.megabytes }.freeze
  # 新しい投稿の既定の公開範囲にできるもの(Mastodonの UserSettings の default_privacy と同じ)
  DEFAULT_PRIVACY_SETTINGS = %w[public unlisted private].freeze
  IMAGE_DESCRIPTION_PARAMS = %i[avatar_description header_description].freeze
  # プロフィールのタブの設定。/api/v1/profile だけが受け取る(Mastodonと同じ)
  PROFILE_TAB_PARAMS = %i[show_media show_media_replies show_featured].freeze

  private

  # プロフィールの編集で受け取る項目(update_credentials と /api/v1/profile で同じ)。
  # Mastodonが受け取る hide_collections は、このサーバに設定が無いので、送られても何も変えない
  def account_params
    params.permit(:display_name, :note, :locked, :bot, :discoverable, :indexable, :avatar, :header,
                  :avatar_description, :header_description, attribution_domains: [], fields_attributes: %i[name value])
  end

  # 送られたタブの設定。真偽値として読めないもの(null など)は変えない
  def profile_tab_attributes_from_params
    PROFILE_TAB_PARAMS.each_with_object({}) do |key, attributes|
      value = ActiveModel::Type::Boolean.new.cast(params[key])
      attributes[key] = value unless value.nil?
    end
  end

  # 送られたアバター・ヘッダーを確かめる。形式か大きさが合わなければ、何も変えずに422を返す(Mastodonと同じ。
  # 応答は項目の保存に失敗したときと同じ形で、details の avatar・header に理由が入る)。
  # 画像を付けるのは、ほかの項目を保存できた後(update_account_attributes)。項目の保存に失敗したときに、
  # 画像だけが変わらないようにする
  def process_file_uploads
    @profile_image_uploads = {}
    PROFILE_IMAGE_SIZE_LIMITS.each do |kind, limit|
      file = params[kind]
      next if file.blank?

      type, message = profile_image_error(file, limit)
      if type
        current_user.errors.add(kind, type, message: message)
        return render_record_invalid(current_user)
      end

      @profile_image_uploads[kind] = file
    end
  end

  # 受け付けられない画像なら、誤りの種類と理由を返す
  def profile_image_error(file, limit)
    # Marcel gemを使って実際のファイル内容からMIMEタイプを判定
    unless file.respond_to?(:tempfile) && PROFILE_IMAGE_TYPES.include?(Marcel::MimeType.for(file))
      return [:invalid, 'must be a JPEG, PNG, GIF or WebP image']
    end
    return [:less_than, "must be smaller than #{limit / 1.megabyte} MB"] if file.size > limit

    [:invalid, 'could not be processed'] unless readable_image?(file)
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

  # 送られた項目を保存し、ブロックの返す値(更新後のアカウント)を応答にする。
  # posting_defaults: 新しい投稿の既定値(source[...])も受け取るか
  # profile_tabs: プロフィールのタブの設定(show_media など)も受け取るか
  def update_account_attributes(posting_defaults: true, profile_tabs: false)
    # アバター・ヘッダーが受け付けられなかったときは、すでに422を返している
    return if performed?

    update_posting_defaults if posting_defaults
    update_params = account_params.except(:avatar, :header, :fields_attributes, :locked, :bot)
    update_params.merge!(locked_and_bot_attributes)
    update_params.merge!(profile_tab_attributes_from_params) if profile_tabs
    # 説明の列はNULLを許さないので、nullで送られた説明は空文字として保存する
    IMAGE_DESCRIPTION_PARAMS.each { |key| update_params[key] = update_params[key].to_s if update_params.key?(key) }

    # 補足情報。添字をキーにしたハッシュ(fields_attributes[0][name]=…)でも、JSONの配列でもよい(Mastodonと同じ)。
    # すべて消したときは空にする(設定画面は、空のときに入力欄を1行出す)
    update_params[:fields] = ProfileFields.serialize(params[:fields_attributes]) if params.key?(:fields_attributes)

    if current_user.update(update_params)
      authorize_all_follow_requests if unlocked?
      # 補足情報のリンクの持ち主の確認。補足情報を変えない保存でも、まだ確かめられていないリンクを確かめ直す(Mastodonと同じ)
      ProfileLinkVerifier.verify_later(current_user)
      attach_profile_images
      ActorActivityDistributor.new(current_user).distribute_saved_profile
      render json: yield
    else
      render_account_update_errors
    end
  rescue UploadedMediaSanitizer::Error
    # 途中で壊れている画像など、書き出し直せなかったもの。元のファイルは保存しない
    current_user.errors.add(:base, :invalid, message: 'Image could not be processed')
    render_record_invalid(current_user)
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

  # 理由は error に入れる(Mastodonと同じ「Validation failed: 理由」。クライアントは error だけを表示する)
  def render_account_update_errors
    Rails.logger.error "Account update failed: #{current_user.errors.full_messages}"
    render_record_invalid(current_user)
  end
end
