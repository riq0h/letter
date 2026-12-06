# frozen_string_literal: true

module ActivityPubFollowHandlers
  extend ActiveSupport::Concern

  private

  # Follow Activity処理
  def handle_follow_activity
    Rails.logger.info '👥 Processing Follow request'
    return head(:accepted) unless addressed_to_target_actor?

    existing_follow = find_existing_follow

    if existing_follow
      refresh_existing_follow(existing_follow)
      head :accepted
      return
    end

    create_follow_request
  end

  # 同じ相手からFollowが再び届いた(Mastodonと同じ扱い)。どちらの場合も、申し込みのidを新しいものにする。
  # Acceptは申し込みのidを指すので、ap_id と follow_activity_ap_id の両方をそろえる。
  # 承認待ちなら、承認はしない(承認制の判断を飛ばさない)。
  # 承認済みなら、Acceptを送り直す(相手がAcceptを取りこぼしたときの再送にあたる)。通知は作り直さない
  def refresh_existing_follow(follow)
    follow.update!(ap_id: @activity['id'], follow_activity_ap_id: @activity['id']) if @activity['id'].present?

    if follow.accepted?
      follow.create_accept_activity
      Rails.logger.info "✅ Follow re-sent, Accept sent again: #{follow.id}"
    else
      Rails.logger.info "⏳ Follow request re-sent, still pending: #{follow.id}"
    end
  end

  def find_existing_follow
    Follow.find_by(
      actor: @sender,
      target_actor: @target_actor
    )
  end

  # Follow・Blockの相手(object)が、このinboxで扱うこちらのユーザ(@target_actor)か。個人のinboxでは
  # URLのユーザ、共有inboxでは object から求めたアカウントが @target_actor になる。Mastodonも object の
  # アカウントを相手にし、こちらのユーザでなければ何もしない
  def addressed_to_target_actor?
    object_uri = ActivityPubOrigin.value_or_id(@activity['object'])
    return true if @target_actor&.local? && object_uri.present? && object_uri == @target_actor.ap_id

    Rails.logger.info "⏭️ Ignored #{@activity['type']} for #{object_uri.inspect} (not #{@target_actor&.ap_id.inspect})"
    false
  end

  def create_follow_request
    # manuallyApprovesFollowersの場合は承認待ちにする
    auto_accept = @target_actor.local? && !@sender.local? && !@target_actor.manually_approves_followers

    follow = Follow.create!(
      actor: @sender,
      target_actor: @target_actor,
      ap_id: @activity['id'],
      follow_activity_ap_id: @activity['id'],
      accepted: auto_accept
    )

    if auto_accept
      # 外部フォローの場合は明示的にAccept activityを送信
      Rails.logger.info '🎯 External follow received, creating Accept activity'
      follow.create_accept_activity
      Notification.create_follow_notification(follow)
      Rails.logger.info "✅ Follow auto-accepted: #{follow.id}"
    else
      # 承認待ちの場合はフォローリクエスト通知を送信
      Notification.create_follow_request_notification(follow)
      Rails.logger.info "⏳ Follow request pending approval: #{follow.id}"
    end

    head :accepted
  rescue ActiveRecord::RecordNotUnique
    Rails.logger.info '⚠️ Follow already exists (concurrent request)'
    head :accepted
  end

  # Accept Activity処理
  def handle_accept_activity
    return handle_quote_request_answer if quote_request_answer?

    Rails.logger.info '✅ Processing Accept activity'

    follow = follow_answered_by_sender(@activity['object'])

    if follow
      follow.accept!
      Rails.logger.info "✅ Follow accepted: #{follow.id}"
    else
      Rails.logger.info "⚠️ Follow not found for Accept from #{@sender&.ap_id}"
    end

    head :accepted
  end

  # Reject Activity処理
  def handle_reject_activity
    return handle_quote_request_answer if quote_request_answer?

    Rails.logger.info '❌ Processing Reject activity'

    follow = follow_answered_by_sender(@activity['object'])

    if follow
      follow.destroy!
      Rails.logger.info "❌ Follow rejected and deleted: #{follow.id}"
    else
      Rails.logger.info "⚠️ Follow not found for Reject from #{@sender&.ap_id}"
    end

    head :accepted
  end

  # Undo Activity処理
  def handle_undo_activity
    Rails.logger.info '↩️ Processing Undo activity'

    object = @activity['object']

    # objectがString（URI）の場合は、記録から組み立て直す
    unless object.is_a?(Hash) || object.respond_to?(:key?)
      Rails.logger.warn "⚠️ Undo object is not a Hash (#{object.class}), attempting to resolve"
      resolved = resolve_undo_object(object.to_s)
      unless resolved
        Rails.logger.warn "⚠️ Could not resolve Undo object: #{object}"
        head :accepted
        return
      end
      object = resolved
    end

    case object['type']
    when 'Follow'
      handle_undo_follow(object)
    when 'Block'
      handle_undo_block(object)
    when 'Like', 'EmojiReact'
      # EmojiReactの取り消しもLikeと同じ(Favourite+Like Activityを削除)
      handle_undo_like(object)
    when 'Announce'
      handle_undo_announce(object)
    else
      Rails.logger.warn "⚠️ Unsupported Undo object: #{object['type']}"
    end

    head :accepted
  end

  # 文字列だけで届いたUndoのobjectを、記録から組み立て直す。Like・Announceなどは受け取った活動の
  # 記録から、Followは送り主のフォローの記録から探す
  def resolve_undo_object(object_uri)
    if (resolved = Activity.find_by(ap_id: object_uri))
      return { 'type' => resolved.activity_type, 'id' => resolved.ap_id, 'object' => resolved.target_ap_id }
    end

    follow = Follow.find_by(actor: @sender, follow_activity_ap_id: object_uri)
    follow && { 'type' => 'Follow', 'id' => object_uri, 'object' => follow.target_actor.ap_id }
  end

  # Undoで取り消す活動の相手(こちらのユーザ)。取り消す活動の object から求める(Mastodonと同じ)。
  # 求まらない(object が無い・こちらのユーザでない)ときは、個人inboxではその持ち主を使い、共有inboxではnil
  def undo_target_actor(object)
    target_uri = ActivityPubOrigin.value_or_id(object['object'])
    target = Actor.find_by(ap_id: target_uri, local: true) if target_uri.present?
    target || (@target_actor if @target_actor&.local?)
  end

  def handle_undo_follow(object)
    # まず正確なIDマッチを試行
    follow = Follow.find_by(actor: @sender, follow_activity_ap_id: object['id']) if object['id'].present?

    # IDが一致しない場合は、同じアクター間のフォローを検索
    unless follow
      Rails.logger.info "↩️ Exact ID not found, searching for any follow from #{@sender.ap_id}"
      target = undo_target_actor(object)
      follow = Follow.find_by(actor: @sender, target_actor: target) if target
    end

    return unless follow

    follow.destroy!
    Rails.logger.info "↩️ Follow undone: #{follow.id} (requested: #{object['id']})"
  end

  def handle_undo_block(object)
    target = undo_target_actor(object)
    return unless target

    # ブロック関係を検索して削除
    block = Block.find_by(actor: @sender, target_actor: target)
    return unless block

    block.destroy!
    Rails.logger.info "🔓 Block undone: #{@sender.ap_id} unblocked #{target.ap_id}"
  end

  def handle_undo_like(object)
    Rails.logger.info '💔 Processing Undo Like activity'

    # Like objectのオブジェクトIDを取得
    liked_object_id = extract_like_object_id_from_undo(object)
    return unless liked_object_id

    # 対象オブジェクトを検索
    target_object = ActivityPubObject.find_by(ap_id: liked_object_id)
    return unless target_object
    return if undoing_unrecorded_reaction?(object, target_object)

    ActiveRecord::Base.transaction do
      # Favouriteレコードを検索して削除
      favourite = Favourite.find_by(actor: @sender, object: target_object)
      if favourite
        # 関連するNotificationも削除
        remove_favourite_notification(favourite, target_object)

        favourite.destroy!
        Rails.logger.info "💔 Like undone: removed favourite #{favourite.id} for object #{target_object.ap_id}"
      end

      # Activityレコードも削除（あれば）
      activity = target_object.activities.find_by(actor: @sender, activity_type: 'Like')
      if activity
        activity.destroy!
        Rails.logger.info "💔 Like activity removed: #{activity.id}"
      end
    end
  end

  # Pleroma・Akkomaは1つの投稿に絵文字リアクションをいくつも送るが、ふぁぼとして記録するのは最初の1つだけ
  # (ActivityPubLikeHandlers)。取り消すLike・EmojiReactのIDが、記録したふぁぼ・LikeのIDと違えば、記録して
  # いないリアクションの取り消しなので何も消さない。取り消すもののIDが無ければ、送り主のふぁぼを消す
  def undoing_unrecorded_reaction?(object, target_object)
    undone_id = object['id'].presence
    return false unless undone_id

    recorded_ids = [Favourite.where(actor: @sender, object: target_object).pick(:ap_id),
                    target_object.activities.where(actor: @sender, activity_type: 'Like').pick(:ap_id)].compact
    return false if recorded_ids.empty? || recorded_ids.include?(undone_id)

    Rails.logger.info "💔 Undo of an unrecorded reaction #{undone_id}: keeping the favourite"
    true
  end

  def handle_undo_announce(object)
    Rails.logger.info '🔄 Processing Undo Announce activity'

    # Announce objectのオブジェクトIDを取得
    announced_object_id = extract_announce_object_id_from_undo(object)
    return unless announced_object_id

    # 対象オブジェクトを検索
    target_object = ActivityPubObject.find_by(ap_id: announced_object_id)
    return unless target_object

    ActiveRecord::Base.transaction do
      # Reblogレコードを検索して削除
      reblog = Reblog.find_by(actor: @sender, object: target_object)
      if reblog
        # 関連するNotificationも削除
        remove_reblog_notification(reblog, target_object)

        HomeFeedManager.remove_reblog(reblog.id)
        reblog.destroy!
        Rails.logger.info "🔄 Announce undone: removed reblog #{reblog.id} for object #{target_object.ap_id}"
      end

      # Activityレコードも削除（あれば）
      activity = target_object.activities.find_by(actor: @sender, activity_type: 'Announce')
      if activity
        activity.destroy!
        Rails.logger.info "🔄 Announce activity removed: #{activity.id}"
      end
    end
  end

  def extract_activity_id(object)
    extract_activity_object_id(object)
  end

  # Accept/Rejectが答えている、こちらのユーザからのフォロー。フォローの相手が送ってきたものに限る
  # (Mastodonと同じ)。リレーからの応答は RelayActivityHandling が扱う
  def follow_answered_by_sender(object)
    return nil if @sender.nil?

    follows = Follow.joins(:actor).where(actors: { local: true }).where(target_actor: @sender)
    follow_ap_id = extract_activity_id(object)
    (follow_ap_id.present? && follows.find_by(follow_activity_ap_id: follow_ap_id)) ||
      follow_from_embedded_object(object, follows)
  end

  # 申し込み(Follow)を丸ごと埋め込んで返すサーバには、IDが一致しなくても、埋め込みの actor
  # (こちらのユーザ)で探す(Mastodonと同じ)
  def follow_from_embedded_object(object, follows)
    return nil unless object.is_a?(Hash) && object['type'] == 'Follow'

    local_actor = Actor.find_by(ap_id: ActivityPubOrigin.value_or_id(object['actor']), local: true)
    local_actor && follows.find_by(actor: local_actor)
  end

  def extract_like_object_id_from_undo(like_object)
    extract_activity_object_id(like_object['object'])
  end

  def extract_announce_object_id_from_undo(announce_object)
    extract_activity_object_id(announce_object['object'])
  end

  def remove_favourite_notification(favourite, target_object)
    remove_interaction_notification(favourite, target_object, 'favourite')
  end

  def remove_reblog_notification(reblog, target_object)
    remove_interaction_notification(reblog, target_object, 'reblog')
  end

  def remove_interaction_notification(interaction, target_object, notification_type)
    notifications = Notification.where(
      account: target_object.actor,
      from_account: interaction.actor,
      notification_type: notification_type,
      activity_type: 'ActivityPubObject',
      activity_id: target_object.id.to_s
    )

    notifications.each do |notification|
      notification.destroy!
      Rails.logger.info "🔔 Removed #{notification_type} notification #{notification.id}"
    end
  end
end
