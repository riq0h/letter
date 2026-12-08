# frozen_string_literal: true

module ActivityPubObjectHandlers
  extend ActiveSupport::Concern
  include ActivityPubVisibilityHelper
  include ActivityPubMediaHandler
  include EmojiTagProcessing

  private

  # Update Activity処理
  def handle_update_activity
    Rails.logger.info '📝 Processing Update activity'

    object_data = @activity['object']
    return head :accepted unless object_data.is_a?(Hash)

    # プロフィールの更新は、Personに限らずアカウントの5種類すべて(botのServiceやGroupなど。Mastodonと同じ)
    if ActorFetcher.actor_type?(object_data['type'])
      update_actor_profile(object_data)
    elsif featured_collection?(object_data)
      update_featured_collection(object_data)
    else
      update_object_content(object_data)
    end

    head :accepted
  end

  # 送り主自身のプロフィールの更新。保存する項目は、登録・取り直しと同じ(RemoteActorRecorder。
  # MastodonもUpdateをProcessAccountServiceで処理する)。署名を確かめた本人からの文書なので、
  # 鍵やinboxもここで入れ替わる。アバター・ヘッダー画像は、受信の処理の中では取りに行かず、ジョブで取り込む。
  # 文書が今と違うハンドルを名乗るときも、WebFingerでの確かめと改名はジョブに任せる
  def update_actor_profile(object_data)
    if object_data['id'] != @sender.ap_id
      Rails.logger.warn "⚠️ Update actor profile rejected: object id #{object_data['id'].inspect} does not match sender #{@sender.ap_id}"
      return
    end

    RemoteActorRecorder.update!(@sender, object_data, handle_check: :later)
    Rails.logger.info "👤 Actor profile updated: #{@sender.username}"
  rescue RemoteActorRecorder::Error => e
    # 反映できない更新は記録して受け取りを終える(500を返すと、相手が同じ更新を送り直し続ける)
    Rails.logger.warn "⚠️ Could not apply profile Update: #{e.message}"
  end

  # 送り主自身の投稿の更新(MastodonのProcessStatusUpdateServiceと同じ分け方。RemoteStatusUpdater)。
  # 遅れて届いた古い更新は反映しない。編集(updated が新しい)なら本文・添付・ハッシュタグを反映し、
  # そうでなければ投票の票数などだけを反映する
  def update_object_content(object_data)
    object = ActivityPubObject.find_by(ap_id: object_data['id'])

    return unless object&.actor == @sender

    updater = RemoteStatusUpdater.new(object, object_data)
    if updater.stale?
      Rails.logger.info "📝 Ignored an Update older than the known edit: #{object.ap_id}"
      return
    end

    is_edit = updater.edit?
    if is_edit
      edited = updater.apply_edit!
      return if edited.nil?
    end

    # Poll投票数の更新処理
    update_poll_from_remote(object, object_data)

    # メンションも編集後の tag に合わせる(Mastodonの update_mentions! と同じ)
    RemoteMentionRecorder.new(object).record(object_data, prune: true) if is_edit

    # 編集で追加/変更されたカスタム絵文字を取り込む（domainはシリアライズ照合キーと揃える）
    process_emoji_tags(object_data['tag'], domain: object.actor&.domain)

    # 添付や投票も含めて更新し終えてから、編集をストリーミングで配る
    StreamingEvent.publish_status_update(object) if edited

    Rails.logger.info "📝 Object updated: #{object.id}"
  end

  # 投稿の本文を含まず、URLだけを示すCreate(fedibirdの限定公開の投稿など)
  def referenced_create?
    @activity['object'].is_a?(String)
  end

  # Mastodonと同じく、投稿を元のサーバから署名付きで取りに行って取り込む。
  # 個人のinboxに届いたものは、取り直した後もその人に宛てたものとして扱う
  def handle_referenced_create
    FetchForwardedObjectJob.perform_later(@activity['object'], @sender.ap_id, nil, delivered_to_actor&.id)
    Rails.logger.info "📝 Create by reference: fetching #{@activity['object']} from its origin"

    head :accepted
  end

  # 他サーバからの引用リクエスト(FEP-044f)。投稿の取得と応答の配送があるため、ジョブで処理する
  def handle_quote_request_activity
    ProcessQuoteRequestJob.perform_later_for(@activity, @sender)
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
    return handle_feature_withdrawn(object_id) if feature_withdrawn?(object_id)

    object = ActivityPubObject.find_by(ap_id: object_id)
    # 投稿より先に削除が届いても、後から届いたCreateで投稿を作らないよう覚えておく
    DeleteArrivedFirst.record!(@sender, object_id) if ActivityPubOrigin.same_host?(object_id, @sender.ap_id)

    if authorized_to_delete?(object)
      HomeFeedManager.remove_by_object(object.id)
      object.destroy!
      Rails.logger.info "🗑️ Object deleted: #{object_id}"
    elsif object
      Rails.logger.warn "⚠️ Delete of #{object_id} by #{@sender.ap_id}, who is not its author"
    else
      # 持っていない投稿の削除は珍しくない(削除をフォロワーのサーバへ広く送る実装が多い)
      Rails.logger.debug { "🗑️ Delete of an object we do not have: #{object_id}" }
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

    return unless (object_data['oneOf'] || object_data['anyOf']).is_a?(Array)

    # 選択肢の読み方と数の上限は、投票を取り込んだときと同じにして、手元の選択肢と順番をそろえる
    vote_counts = Poll.options_from_activitypub(object_data).pluck('votes_count')

    updated_options = object.poll.options.each_with_index.map do |option, index|
      option.merge('votes_count' => vote_counts[index] || 0)
    end

    # 締切も届いた文書に合わせる(締切のない投票が締め切られたときや、締切が変わったとき)。受け取った時刻を、
    # 最後に取得した時刻として残す(どちらもMastodonの ProcessStatusUpdateService#update_poll! と同じ)
    poll = object.poll
    previous_expires_at = poll.expires_at
    poll.update_columns(
      options: updated_options,
      votes_count: vote_counts.sum,
      voters_count: object_data['votersCount'] || vote_counts.sum,
      expires_at: Poll.expiry_from_activitypub(object_data),
      last_fetched_at: Time.current
    )
    # すでに締め切った投票は、締切の値が変わっても通知のジョブを積み直さない
    # (Mastodonの ProcessStatusUpdateService#queue_poll_notifications! と同じ)
    if poll.expires_at.present? && poll.expires_at != previous_expires_at && !previous_expires_at&.past?
      PollExpirationNotifyJob.set(wait_until: poll.expires_at).perform_later(poll.id)
    end

    Rails.logger.info "📊 Poll updated with remote vote counts for object #{object.id}"
  end
end
