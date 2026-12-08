# frozen_string_literal: true

class ConfigController < ApplicationController
  include BulkEmojiActions
  include ConfigBuilder
  include EmojiFiltering

  PROFILE_IMAGES = %i[avatar header].freeze
  PROFILE_LIST_FIELDS = %w[also_known_as attribution_domains].freeze

  before_action :authenticate_user!
  before_action :load_failed_job_count, only: %i[show update]

  # GET /config
  def show
    @config = current_instance_config
  end

  # PATCH /config
  def update
    if update_instance_config && update_user_profile
      redirect_to config_path, notice: I18n.t('config.updated')
    else
      @config = current_instance_config
      flash.now[:alert] = update_failed_message
      render :show, status: :unprocessable_content
    end
  end

  # GET /config/custom_emojis
  def custom_emojis
    @tab = params[:tab] || 'local'
    @custom_emojis = base_emoji_scope_for_tab(@tab)
    @custom_emojis = apply_emoji_filters(@custom_emojis)

    # リモートドメインの統計情報
    return unless @tab == 'remote'

    @remote_domains = CustomEmoji.remote.group(:domain).count
  end

  # GET /config/relays
  def relays
    @relays = Relay.all
  end

  # GET /config/custom_emojis/new
  def new_custom_emoji
    @custom_emoji = CustomEmoji.new
  end

  # POST /config/custom_emojis
  # 自分のサーバの絵文字は画像が必須なので、画像を先に付けてから検証・保存する
  def create_custom_emoji
    emoji_params = custom_emoji_params
    image_file = emoji_params.delete(:image)

    @custom_emoji = CustomEmoji.new(emoji_params)

    if image_file.blank?
      @custom_emoji.errors.add(:image, '画像を選択してください')
      return render :new_custom_emoji, status: :unprocessable_content
    end

    @custom_emoji.attach_image_with_folder(io: image_file, filename: image_file.original_filename,
                                           content_type: image_file.content_type)
    if @custom_emoji.save
      redirect_to config_custom_emojis_path, notice: t('custom_emojis.created')
    else
      discard_unsaved_emoji_image(@custom_emoji)
      render :new_custom_emoji, status: :unprocessable_content
    end
  rescue StandardError => e
    Rails.logger.error "Failed to create custom emoji: #{e.message}"
    discard_unsaved_emoji_image(@custom_emoji)
    @custom_emoji.errors.add(:image, 'アップロードに失敗しました')
    render :new_custom_emoji, status: :unprocessable_content
  end

  # GET /config/custom_emojis/:id/edit
  def edit_custom_emoji
    @custom_emoji = CustomEmoji.find(params[:id])
  end

  # PATCH /config/custom_emojis/:id
  def update_custom_emoji
    @custom_emoji = CustomEmoji.find(params[:id])

    if @custom_emoji.update(custom_emoji_params)
      redirect_to config_custom_emojis_path, notice: t('custom_emojis.updated')
    else
      render :edit_custom_emoji, status: :unprocessable_content
    end
  end

  # DELETE /config/custom_emojis/:id
  def destroy_custom_emoji
    @custom_emoji = CustomEmoji.find(params[:id])
    @custom_emoji.destroy
    redirect_to config_custom_emojis_path(emoji_list_params), notice: t('custom_emojis.deleted')
  end

  # PATCH /config/custom_emojis/:id/enable
  def enable_custom_emoji
    @custom_emoji = CustomEmoji.find(params[:id])
    @custom_emoji.update(disabled: false)
    redirect_to config_custom_emojis_path(emoji_list_params), notice: t('custom_emojis.enabled')
  end

  # PATCH /config/custom_emojis/:id/disable
  def disable_custom_emoji
    @custom_emoji = CustomEmoji.find(params[:id])
    @custom_emoji.update(disabled: true)
    redirect_to config_custom_emojis_path(emoji_list_params), notice: t('custom_emojis.disabled')
  end

  # POST /config/custom_emojis/bulk_action
  def bulk_action_custom_emojis
    emoji_ids = params[:emoji_ids]&.reject(&:blank?)
    action_type = params[:action_type]

    if emoji_ids.blank?
      redirect_to config_custom_emojis_path(emoji_list_params), alert: t('custom_emojis.no_selection')
      return
    end

    result = process_bulk_emoji_action(action_type, emoji_ids, detailed_messages: true, detailed_copy_messages: true)
    redirect_to config_custom_emojis_path(emoji_list_params), result
  end

  # POST /config/custom_emojis/copy_remote
  def copy_remote_emojis
    emoji_ids = params[:emoji_ids]&.reject(&:blank?)

    if emoji_ids.blank?
      redirect_to config_custom_emojis_path(tab: 'remote'), alert: t('custom_emojis.copy_no_selection')
      return
    end

    copy_service = RemoteEmojiCopyService.new
    results = copy_service.copy_multiple(emoji_ids)

    if results[:success_count].positive?
      message = "#{results[:success_count]}個の絵文字をローカルにコピーしました"
      message += "（#{results[:failed_count]}個は失敗）" if results[:failed_count].positive?
      redirect_to config_custom_emojis_path(tab: 'local'), notice: message
    else
      error_details = results[:failed_copies].map { |f| "#{f[:emoji].shortcode}: #{f[:error]}" }.join(', ')
      redirect_to config_custom_emojis_path(tab: 'remote'), alert: "すべての絵文字のコピーに失敗しました: #{error_details}"
    end
  end

  # POST /config/custom_emojis/discover_remote
  def discover_remote_emojis
    domain = params[:domain]&.strip

    if domain.present?
      # 特定ドメインからの発見
      RemoteEmojiDiscoveryJob.perform_later(domain)
      redirect_to config_custom_emojis_path(tab: 'remote'), notice: "#{domain} からの絵文字発見を開始しました"
    elsif RemoteEmojiDiscoveryJob.start_sweep
      # 全ドメインからの発見
      redirect_to config_custom_emojis_path(tab: 'remote'), notice: t('custom_emojis.discovery_started')
    else
      redirect_to config_custom_emojis_path(tab: 'remote'), alert: t('custom_emojis.discovery_running')
    end
  end

  # === Relay Management Actions ===

  # POST /config/relays
  # 受信箱のURLか、リレーのハンドル(@relay@relay.example)で登録する。
  # ハンドルのときは、リレーのアクターを取得して受信箱を決める(RelayHandleResolver)
  def create_relay
    entry = params[:inbox_url]&.strip

    if entry.blank?
      redirect_to config_relays_path, alert: t('relays.url_required')
      return
    end

    relay = build_relay(entry)

    if relay.already_registered?
      redirect_to config_relays_path, alert: t('relays.already_registered')
    elsif relay.save
      redirect_to config_relays_path, notice: t('relays.added')
    else
      redirect_to config_relays_path, alert: "リレーの追加に失敗しました: #{relay.errors.full_messages.join(', ')}"
    end
  rescue RelayHandleResolver::Error => e
    redirect_to config_relays_path, alert: e.message
  end

  # PATCH /config/relays/:id
  def update_relay
    relay = Relay.find(params[:id])
    action = params[:action_type] || params[:relay]&.dig(:action)

    case action
    when 'enable'
      enable_relay(relay)
    when 'disable'
      disable_relay(relay)
    when 'direction'
      change_relay_direction(relay)
    else
      redirect_to config_relays_path, alert: t('relays.invalid_action')
    end
  rescue ActiveRecord::RecordNotFound
    redirect_to config_relays_path, alert: t('relays.not_found')
  end

  # DELETE /config/relays/:id
  # 購読をやめてから消す。届いた投稿の印を外すのに時間がかかるので、ジョブ(DestroyRelayJob)で行う
  def destroy_relay
    relay = Relay.find(params[:id])

    # 接続済みの場合は先に切断
    if relay.accepted? || relay.pending?
      unfollow_service = RelayUnfollowService.new
      unfollow_service.call(relay)
    end

    DestroyRelayJob.perform_later(relay.id)
    redirect_to config_relays_path, notice: t('relays.deletion_started')
  rescue ActiveRecord::RecordNotFound
    redirect_to config_relays_path, alert: t('relays.not_found')
  end

  private

  # 失敗したまま残っているジョブの数。キューのデータベースを読めないときは表示しない
  def load_failed_job_count
    @failed_job_count = SolidQueue::FailedExecution.count
  rescue StandardError => e
    Rails.logger.warn "Failed to count failed jobs: #{e.message}"
    @failed_job_count = nil
  end

  def update_instance_config
    params = config_params
    return false if params.nil?

    save_config(params)
  rescue StandardError => e
    Rails.logger.error "Config update failed: #{e.message}"
    false
  end

  def update_user_profile
    return true if params[:actor].blank?

    actor_params = params.expect(actor: [:note, :avatar, :header, :display_name, :avatar_description, :header_description,
                                         :remove_avatar, :remove_header, :also_known_as, :attribution_domains,
                                         { fields: %i[name value] }])
    # 前のアカウントの URI と、記事の作者として載せてよいサイトのドメインは、1行に1つ
    PROFILE_LIST_FIELDS.each { |key| actor_params[key] = actor_params[key].split(/\R/) if actor_params[key].is_a?(String) }
    # 「削除する」を選んだ画像。同時に新しい画像を選んだときは、新しい画像を残す
    removals = PROFILE_IMAGES.select { |kind| actor_params.delete("remove_#{kind}") == '1' && actor_params[kind].blank? }
    # 説明の入力欄(textarea)は改行を CRLF で送る。API から保存した説明と同じ LF にそろえる
    PROFILE_IMAGES.each do |kind|
      key = "#{kind}_description"
      actor_params[key] = actor_params[key].gsub("\r\n", "\n") if actor_params[key].is_a?(String)
    end

    # 補足情報。入力欄は常に1行以上あるので、全行を空にして送られたときは補足情報をすべて消す(空にすると、次に
    # 開いたときも入力欄が1行出る)。数と長さの上限は、クライアントからの編集(update_credentials)と同じ
    actor_params[:fields] = ProfileFields.serialize(params[:actor][:fields]) if params[:actor].key?(:fields)

    # アバター・ヘッダーは、ほかの項目を保存できてから付ける(保存を断られたときに、画像だけが差し替わらないように。
    # クライアントからの編集と同じ順)
    avatar = actor_params.delete(:avatar)
    header = actor_params.delete(:header)
    # 画像を外すときは、その説明も消す。画像を外すのも、ほかの項目を保存できた後
    removals.each { |kind| actor_params["#{kind}_description"] = '' }
    return false unless current_user.update(actor_params)

    # 補足情報のリンクの持ち主の確認(クライアントからの編集と同じ)
    ProfileLinkVerifier.verify_later(current_user)
    process_avatar_upload(avatar) if avatar.present?
    process_header_upload(header) if header.present?
    removals.each { |kind| ActorImageProcessor.new(current_user).remove_image(kind) }
    true
  rescue StandardError => e
    Rails.logger.error "User profile update failed: #{e.message}"
    false
  end

  def process_avatar_upload(uploaded_file)
    processor = ActorImageProcessor.new(current_user)
    processor.attach_avatar_with_folder(
      io: uploaded_file,
      filename: uploaded_file.original_filename,
      content_type: uploaded_file.content_type
    )
  end

  def process_header_upload(uploaded_file)
    processor = ActorImageProcessor.new(current_user)
    processor.attach_header_with_folder(
      io: uploaded_file,
      filename: uploaded_file.original_filename,
      content_type: uploaded_file.content_type
    )
  end

  # 保存できなかったときの知らせ。どの欄が悪いか分かるものは、その欄のことを書く
  def update_failed_message
    client_url = params.dig(:config, :interaction_client_url)
    normalized = InstanceConfig.normalize_client_url(client_url)
    return I18n.t('config.invalid_interaction_client_url') if normalized.present? && !InstanceConfig.client_url?(normalized)

    invalid_list = PROFILE_LIST_FIELDS.find { |key| current_user.errors.include?(key.to_sym) }
    # 上限は ActorProfileSettings::MAX_ALSO_KNOWN_AS・MAX_ATTRIBUTION_DOMAINS
    return I18n.t("config.invalid_#{invalid_list}", max: ActorProfileSettings.const_get("MAX_#{invalid_list.upcase}")) if invalid_list

    I18n.t('config.update_failed')
  end

  def save_config(new_config)
    InstanceConfig.bulk_update(new_config.compact)
  end

  def config_params
    return nil unless params[:config]

    params.expect(
      config: %i[instance_name
                 instance_description
                 instance_contact_email
                 instance_maintainer
                 blog_footer
                 background_color
                 interaction_client_url]
    )
  end

  def current_instance_config
    build_base_config
  end

  def base_emoji_scope
    CustomEmoji.includes(:image_attachment).order(created_at: :desc)
  end

  def custom_emoji_params
    params.expect(custom_emoji: %i[shortcode image disabled visible_in_picker category_id])
  end

  # 保存できなかった絵文字の画像を消す。R2では付けた時点でアップロード済みなので、残すと使われないファイルになる
  def discard_unsaved_emoji_image(custom_emoji)
    return if custom_emoji.nil? || custom_emoji.persisted?

    blob = custom_emoji.image.blob if custom_emoji.image.attached?
    blob.purge if blob&.persisted?
  rescue StandardError => e
    Rails.logger.warn "Failed to discard an unsaved emoji image: #{e.message}"
  end

  def build_relay(entry)
    return Relay.new(inbox_url: entry, state: 'idle') unless RelayHandleResolver.handle?(entry)

    resolved = RelayHandleResolver.new.call(entry)
    Relay.new(inbox_url: resolved.inbox_url, actor_uri: resolved.actor_uri, state: 'idle')
  end

  def enable_relay(relay)
    if relay.idle? || relay.rejected?
      # ActivityPub Follow アクティビティを送信
      follow_service = RelayFollowService.new
      success = follow_service.call(relay)

      if success
        redirect_to config_relays_path, notice: t('relays.connection_started')
      else
        redirect_to config_relays_path, alert: "リレーへの接続に失敗しました: #{relay.last_error}"
      end
    else
      redirect_to config_relays_path, alert: t('relays.already_processing')
    end
  end

  def disable_relay(relay)
    if relay.accepted? || relay.pending?
      # ActivityPub Undo Follow アクティビティを送信
      unfollow_service = RelayUnfollowService.new
      success = unfollow_service.call(relay)

      if success && relay.last_error.blank?
        redirect_to config_relays_path, notice: t('relays.disconnected')
      elsif success
        redirect_to config_relays_path, alert: "切断しましたが、リレーへの通知に失敗しました: #{relay.last_error}"
      else
        redirect_to config_relays_path, alert: "リレーからの切断に失敗しました: #{relay.last_error}"
      end
    else
      relay.update!(state: 'idle')
      redirect_to config_relays_path, notice: t('relays.reset')
    end
  end

  # 向きを変える。購読(Follow)はどちらの向きでも同じ(Mastodonも向きで Follow を変えない)なので、申し込み直さない
  def change_relay_direction(relay)
    direction = params[:direction].to_s

    if Relay::DIRECTIONS.include?(direction)
      relay.update!(direction: direction)
      redirect_to config_relays_path, notice: t("relays.direction_changed.#{direction}")
    else
      redirect_to config_relays_path, alert: t('relays.invalid_direction')
    end
  end
end
