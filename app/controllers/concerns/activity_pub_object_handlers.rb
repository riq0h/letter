# frozen_string_literal: true

require 'stringio'

module ActivityPubObjectHandlers
  extend ActiveSupport::Concern
  include ActivityPubVisibilityHelper
  include ActivityPubMediaHandler
  include ActorAttachmentProcessing
  include EmojiTagProcessing

  private

  # Update Activity処理
  def handle_update_activity
    Rails.logger.info '📝 Processing Update activity'

    object_data = @activity['object']

    # プロフィールの更新は、Personに限らずアカウントの5種類すべて(botのServiceやGroupなど。Mastodonと同じ)
    if ActorFetcher.actor_type?(object_data['type'])
      update_actor_profile(object_data)
    else
      update_object_content(object_data)
    end

    head :accepted
  end

  def update_actor_profile(object_data)
    # オリジン検証: objectのidがsenderのap_idと一致することを確認
    if object_data['id'].present? && object_data['id'] != @sender.ap_id
      Rails.logger.warn "⚠️ Update actor profile rejected: object id #{object_data['id']} does not match sender #{@sender.ap_id}"
      return
    end

    update_attrs = {
      display_name: decode_actor_display_name(object_data),
      note: decode_actor_note(object_data),
      raw_data: object_data.to_json
    }

    # fieldsが存在する場合は更新（エンティティデコード付き）
    if object_data['attachment'].is_a?(Array)
      fields = object_data['attachment'].filter_map do |attachment|
        next unless attachment['type'] == 'PropertyValue'

        {
          'name' => decode_field_text(attachment['name']),
          'value' => decode_field_text(attachment['value'])
        }
      end
      update_attrs[:fields] = fields.to_json unless fields.empty?
    end

    # アカウントの種類(botの切り替えで Person と Service が入れ替わる。Mastodonと同じく反映する)
    actor_type = ActorFetcher.actor_type_of(object_data['type'])
    update_attrs[:actor_type] = actor_type if actor_type

    # discoverable設定
    update_attrs[:discoverable] = object_data['discoverable'] if object_data.key?('discoverable')

    # manuallyApprovesFollowers設定
    update_attrs[:manually_approves_followers] = object_data['manuallyApprovesFollowers'] if object_data.key?('manuallyApprovesFollowers')

    @sender.update!(update_attrs)

    # 表示名・自己紹介のカスタム絵文字を取り込む(画像差し替え時のURL更新もここで反映される。
    # 以前は未処理で、プロフィール上の絵文字だけ古い画像URLのまま残っていた)
    process_emoji_tags(object_data['tag'], domain: @sender.domain)

    # アバター・ヘッダー画像を更新
    ActorCreationService.new.send(:attach_remote_images, @sender, object_data)

    Rails.logger.info "👤 Actor profile updated: #{@sender.username}"
  end

  def update_object_content(object_data)
    object = ActivityPubObject.find_by(ap_id: object_data['id'])

    return unless object&.actor == @sender

    unless object.update(build_update_attributes(object_data))
      # 保存できない編集は記録して受け取りを終える(500を返すと、相手が同じ編集を送り直し続ける)
      Rails.logger.warn "⚠️ Could not apply Update to #{object.ap_id}: #{object.errors.full_messages.join(', ')}"
      return
    end
    edited = object.saved_change_to_edited_at? && object.edited_at.present?

    # メディア添付の更新処理
    update_object_attachments(object, object_data)

    # Poll投票数の更新処理
    update_poll_from_remote(object, object_data)

    # メンションも編集後の tag に合わせる(Mastodonの update_mentions! と同じ)
    RemoteMentionRecorder.new(object).record(object_data, prune: true)

    # 編集で追加/変更されたカスタム絵文字を取り込む（domainはシリアライズ照合キーと揃える）
    process_emoji_tags(object_data['tag'], domain: object.actor&.domain)

    # 添付や投票も含めて更新し終えてから、編集をストリーミングで配る
    StreamingEvent.publish_status_update(object) if edited

    Rails.logger.info "📝 Object updated: #{object.id}"
  end

  def build_update_attributes(object_data)
    update_attrs = {
      content: object_data['content'],
      content_plaintext: ActivityPub::HtmlStripper.strip(object_data['content']),
      summary: object_data['summary'],
      sensitive: object_data['sensitive'] || false,
      # 編集後の文書に書かれた言語にする。書かれていなければ nil(Mastodonと同じ)
      language: ActivityPubLanguage.of(object_data),
      raw_data: object_data.to_json
    }

    # updated フィールドがある場合は edited_at を設定
    if object_data['updated'].present?
      update_attrs[:edited_at] = Time.zone.parse(object_data['updated'])
      Rails.logger.info "📝 Setting edited_at to #{object_data['updated']}"
    end

    update_attrs
  end

  def update_object_attachments(object, object_data)
    attachments = object_data['attachment']
    return unless attachments.is_a?(Array)

    Rails.logger.info "📎 Updating #{attachments.length} attachments for object #{object.id}"

    # 既存のメディア添付を削除
    object.media_attachments.destroy_all

    # 新しいメディア添付を作成
    attachments.each do |attachment|
      next unless attachment.is_a?(Hash) && attachment['type'] == 'Document'

      create_remote_media_attachment(object, attachment)
    end
  end

  def create_remote_media_attachment(object, attachment_data)
    # 添付のURLは http(s) のものだけを使う(Mastodonと同じ)
    url = ActivityPubOrigin.http_url(attachment_data['url'])
    return if url.nil?

    file_name = extract_filename_from_url(url)
    media_type = determine_media_type_from_content_type(attachment_data['mediaType'])

    media_attrs = {
      actor: object.actor,
      object: object,
      remote_url: url,
      content_type: attachment_data['mediaType'],
      media_type: media_type,
      file_name: file_name,
      file_size: 1,
      description: attachment_data['name'],
      width: attachment_data['width'],
      height: attachment_data['height'],
      blurhash: attachment_data['blurhash']
    }

    media = MediaAttachment.create!(media_attrs)
    # 新しく受け取った投稿と同じく、取り込みのジョブを積む(動画のサムネイルも取り込んだファイルから作る)
    RemoteMediaDownloadJob.perform_later(media.id) if media.supported_format?
    Rails.logger.info "📎 Created remote media attachment: #{url}"
  rescue ActiveRecord::RecordInvalid => e
    Rails.logger.warn "⚠️ Failed to create media attachment: #{e.message}"
  end

  # 投稿の本文を含まず、URLだけを示すCreate(fedibirdの限定公開の投稿など)
  def referenced_create?
    @activity['object'].is_a?(String)
  end

  # Mastodonと同じく、投稿を元のサーバから署名付きで取りに行って取り込む
  def handle_referenced_create
    FetchForwardedObjectJob.perform_later(@activity['object'], @sender.ap_id)
    Rails.logger.info "📝 Create by reference: fetching #{@activity['object']} from its origin"

    head :accepted
  end

  # 他サーバからの引用リクエスト(FEP-044f)。投稿の取得と応答の配送があるため、ジョブで処理する
  def handle_quote_request_activity
    ProcessQuoteRequestJob.perform_later(@activity.to_h, @sender.id)
    Rails.logger.info "💬 Quote request from #{@sender.ap_id} for #{ActivityPubOrigin.value_or_id(@activity['object'])}"

    head :accepted
  end

  # こちらが送った引用の承認リクエストへの応答(Accept/Reject)か
  def quote_request_answer?
    QuotePost.from_quote_request_ap_id(ActivityPubOrigin.value_or_id(@activity['object'])).present?
  end

  # 承認の証明の確認と投稿の配送し直しがあるため、ジョブで処理する
  def handle_quote_request_answer
    quote_post = QuotePost.from_quote_request_ap_id(ActivityPubOrigin.value_or_id(@activity['object']))
    ProcessQuoteRequestAnswerJob.perform_later(quote_post.id, @activity['type'], @sender.id,
                                               ActivityPubOrigin.value_or_id(@activity['result']))
    Rails.logger.info "💬 Quote request #{@activity['type']}: #{quote_post.quote_request_ap_id}"

    head :accepted
  end

  # 引用を承認した作者が、承認の証明を削除(=承認を取り消し)したか
  def revoked_quote_authorization?(object_id)
    object_id.present? && QuotePost.exists?(quote_authorization_url: object_id)
  end

  def handle_quote_authorization_revoked(object_id)
    QuotePost.where(quote_authorization_url: object_id).find_each do |quote_post|
      ProcessQuoteRequestAnswerJob.perform_later(quote_post.id, 'Revoke', @sender.id)
    end
    Rails.logger.info "💬 Quote authorization revoked: #{object_id}"

    head :accepted
  end

  # Delete Activity処理
  def handle_delete_activity
    Rails.logger.info '🗑️ Processing Delete activity'

    object_id = extract_delete_object_id
    return handle_account_deletion if account_deletion?(object_id)
    return handle_quote_authorization_revoked(object_id) if revoked_quote_authorization?(object_id)

    object = ActivityPubObject.find_by(ap_id: object_id)

    if authorized_to_delete?(object)
      HomeFeedManager.remove_by_object(object.id)
      object.destroy!
      Rails.logger.info "🗑️ Object deleted: #{object_id}"
    else
      Rails.logger.warn "⚠️ Object not found or unauthorized: #{object_id}"
    end

    head :accepted
  end

  def extract_delete_object_id
    extract_activity_object_id(@activity['object'])
  end

  # アカウント自身を対象にしたDeleteは、そのアカウントが削除されたことを表す
  def account_deletion?(object_id)
    object_id.present? && object_id == @sender.ap_id && !@sender.local?
  end

  # 投稿などの後始末は件数が多いことがあるため、ジョブで行う(Mastodonと同じく投稿ごと消す)
  def handle_account_deletion
    DeleteRemoteActorJob.perform_later(@sender.id)
    Rails.logger.info "🗑️ Account deletion scheduled: #{@sender.ap_id}"

    head :accepted
  end

  def authorized_to_delete?(object)
    object&.actor == @sender
  end

  def update_poll_from_remote(object, object_data)
    return unless object.poll

    poll_options = object_data['oneOf'] || object_data['anyOf']
    return unless poll_options.is_a?(Array)

    vote_counts = poll_options.map { |opt| opt.dig('replies', 'totalItems') || 0 }

    updated_options = object.poll.options.each_with_index.map do |option, index|
      option.merge('votes_count' => vote_counts[index] || 0)
    end

    object.poll.update_columns(
      options: updated_options,
      votes_count: vote_counts.sum,
      voters_count: object_data['votersCount'] || vote_counts.sum
    )

    Rails.logger.info "📊 Poll updated with remote vote counts for object #{object.id}"
  end

  # 可視性判定
end
