# frozen_string_literal: true

# 個人のinboxと共有のinboxに共通の受信処理(種類ごとの振り分け・Createの取り込み・送り主のブロックの確認・
# エラーへの応答)。各コントローラは、宛先のアクター(@target_actor)の決め方と delivered_to_actor だけを持つ
module ActivityPubInboxProcessing
  extend ActiveSupport::Concern

  included do
    include ActivityPubVerification
    include ForwardedActivityHandling
    include ActivityPubHandlers
    include ActivityPubObjectHandlers
    include ActivityPubCollectionHandlers
    include ActivityPubFeatureHandlers
    include RelayActivityHandling
    include ErrorResponseHelper

    rescue_from ActivityPub::SignatureError, with: :handle_signature_error
    rescue_from ActivityPubHttpClient::TemporaryFailure, with: :handle_signer_fetch_failure
    rescue_from ActivityPub::ValidationError, with: :handle_validation_error

    # 外部からのPOSTなので、CSRFトークンは確かめない
    skip_before_action :verify_authenticity_token
  end

  private

  # 転送されたもの・リレーが送ってきたもの・それ以外に分けて処理する
  def process_inbox_activity
    return handle_forwarded_activity if forwarded_activity?
    return handle_relay_activity if sending_relay

    dispatch_activity
  rescue StandardError => e
    handle_general_error(e)
  end

  def dispatch_activity
    case @activity['type']
    when 'Follow' then handle_follow_activity
    when 'Accept' then handle_accept_activity
    when 'Reject' then handle_reject_activity
    when 'Undo' then handle_undo_activity
    when 'Create' then handle_create_activity_with_organizer
    when 'Update' then handle_update_activity
    when 'Delete' then handle_delete_activity
    when 'Announce' then handle_announce_activity
    # EmojiReact(Pleroma/Akkoma系)はLikeと同様に処理する(reaction付きふぁぼ)
    when 'Like', 'EmojiReact' then handle_like_activity
    when 'Block' then handle_block_activity
    when 'Add' then handle_add_activity
    when 'Remove' then handle_remove_activity
    when 'QuoteRequest' then handle_quote_request_activity
    when 'FeatureRequest' then handle_feature_request_activity
    when 'Move' then handle_move_activity
    else handle_unsupported_activity
    end
  end

  # 個人のinboxに届いた投稿は、その人に宛てたものとして扱う(Mastodonの delivered_to_account_id と同じ)。
  # 共有のinboxには持ち主がいないので、delivered_to_actor はnil
  def handle_create_activity_with_organizer
    return handle_referenced_create if referenced_create?

    result = CreateActivityOrganizer.call(@activity, @sender, delivered_to: delivered_to_actor)

    # 失敗の詳細(こちらの不具合ならerror)はCreateActivityOrganizerが残している
    Rails.logger.warn "⚠️ Create activity not processed: #{result.error}" unless result.success?
    # データベースのロックなどで取り込めなかったときは、相手に送り直してもらう(何も保存していない)
    return head :service_unavailable if result.retryable?

    # アバター未取り込みの送信者は先回りで到達確認(ジョブ・24hに1回)。保存しなかった投稿の送信者には行わない
    @sender&.enqueue_avatar_prefetch if result.success? && result.object
    head :accepted
  end

  def handle_unsupported_activity
    Rails.logger.warn "⚠️ Unsupported activity type: #{@activity['type']}"
    head :accepted # ActivityPubでは未対応でも202を返す
  end

  # 宛先のアクターが、送り主(アカウントかドメイン)をブロックしていれば受け取らない。
  # 転送・リレー経由の活動では作者を取りに行かないので、手元に無い作者はドメインだけで確かめる。
  # コレクションに載せたいという依頼(FeatureRequest)は受け取り、ジョブが拒否(Reject)を返す
  # (Mastodonと同じ。ここで受け取らないと、相手の側では項目が承認待ちのまま残る)
  def reject_blocked_sender
    return if @activity&.dig('type') == 'FeatureRequest'
    return unless @target_actor&.local? && (@sender || forwarded_activity?)

    if @target_actor.blocking?(@sender)
      log_blocked_activity('Blocked actor')
      head :forbidden
    elsif @target_actor.domain_blocking?(@sender || author_domain)
      log_blocked_activity('Domain blocked actor', "(#{author_domain})")
      head :forbidden
    end
  end

  def log_blocked_activity(prefix, suffix = '')
    Rails.logger.info "🚫 #{prefix} #{ActivityPubOrigin.value_or_id(@activity['actor'])} #{suffix} " \
                      "tried to send #{@activity['type']} to #{@target_actor.ap_id}"
  end

  # 署名を確かめられなかったときは、こちらの障害ではないので401で返す。
  # 重なったパラメータで断るときは、Mastodonと同じ理由を本文に書く
  def handle_signature_error(error)
    actor_uri = ActivityPubOrigin.value_or_id(@activity&.dig('actor')) || 'unknown'
    Rails.logger.warn "🔐 HTTP signature verification failed for #{actor_uri}: #{error.message}"

    message = error.is_a?(ActivityPub::DuplicateSignatureParameterError) ? error.message : 'Signature verification failed'
    render json: { error: message }, status: :unauthorized
  end

  # 署名を確かめるのに要る相手の文書(署名者の鍵・送り主のアカウント)を、相手のサーバの一時的な不調
  # (応答が無い・5xx・429など)で取れなかった。署名が合うかどうかはまだ分からないので、時間を置いて
  # 送り直してもらえるよう503で返す。401を受けると送り直さずに諦める実装が多い。
  # (Mastodonも鍵の取得の失敗で503を返すが、接続の失敗・時間切れのときだけ。letterは相手の一時的な応答でも503にする)
  def handle_signer_fetch_failure(error)
    actor_uri = ActivityPubOrigin.value_or_id(@activity&.dig('actor')) || 'unknown'
    Rails.logger.warn "🔐 Could not fetch remote data for signature verification of #{actor_uri}: #{error.message}"

    render json: { error: "Failed to fetch remote data: #{error.message}" }, status: :service_unavailable
  end

  # 読めない本文(JSONでない・大きすぎる・@contextが無いなど)は、こちらの障害ではないので422で返す
  def handle_validation_error(error)
    Rails.logger.warn "❌ ActivityPub validation error: #{error.message}"
    render json: { error: error.message }, status: :unprocessable_content
  end
end
