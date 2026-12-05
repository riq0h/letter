# frozen_string_literal: true

class InboxController < ApplicationController
  include ActivityPubVerification
  include ForwardedActivityHandling
  include ActivityPubHandlers
  include ActivityPubObjectHandlers
  include ActivityPubCollectionHandlers
  include RelayActivityHandling
  include ErrorResponseHelper

  # エラーハンドリング
  rescue_from ActivityPub::SignatureError, with: :handle_signature_error

  # CSRFトークン無効化（外部からのPOST）
  skip_before_action :verify_authenticity_token

  # Content-Type検証
  before_action :verify_content_type
  before_action :find_target_actor
  before_action :parse_activity_json
  before_action :skip_unknown_actor_activity
  before_action :verify_http_signature
  before_action :find_or_create_sender
  before_action :check_if_sender_blocked

  def create
    Rails.logger.info "📥 Inbox: Received #{@activity['type']} from #{ActivityPubOrigin.value_or_id(@activity['actor'])}"
    return handle_forwarded_activity if forwarded_activity?
    return handle_relay_activity if sending_relay

    process_activity
  rescue StandardError => e
    handle_general_error(e)
  end

  private

  # 署名検証失敗時の処理
  def handle_signature_error(error)
    actor_uri = @activity&.dig('actor') || 'unknown'
    Rails.logger.warn "🔐 HTTP signature verification failed for #{actor_uri}: #{error.message}"

    # クライアント側エラーとして401で返す（サーバエラーにしない）
    render json: { error: 'Signature verification failed' }, status: :unauthorized
  end

  def process_activity
    case @activity['type']
    when 'Follow'
      handle_follow_activity
    when 'Accept'
      handle_accept_activity
    when 'Reject'
      handle_reject_activity
    when 'Undo'
      handle_undo_activity
    when 'Create'
      handle_create_activity_with_organizer
    when 'Update'
      handle_update_activity
    when 'Delete'
      handle_delete_activity
    when 'Announce'
      handle_announce_activity
    when 'Like', 'EmojiReact'
      # EmojiReact(Pleroma/Akkoma系)はLikeと同様に処理する(reaction付きふぁぼ)
      handle_like_activity
    when 'Block'
      handle_block_activity
    when 'Add'
      handle_add_activity
    when 'Remove'
      handle_remove_activity
    when 'QuoteRequest'
      handle_quote_request_activity
    when 'Move'
      handle_move_activity
    else
      handle_unsupported_activity
    end
  end

  # このinboxの持ち主
  def delivered_to_actor
    @target_actor
  end

  def handle_create_activity_with_organizer
    return handle_referenced_create if referenced_create?

    # 個人のinboxに届いた投稿は、その人に宛てたものとして扱う(Mastodonの delivered_to_account_id と同じ)
    result = CreateActivityOrganizer.call(@activity, @sender, delivered_to: delivered_to_actor)

    Rails.logger.error "Create activity failed: #{result.error}" unless result.success?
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

  def handle_validation_error(error)
    Rails.logger.error "❌ ActivityPub validation error: #{error.message}"
    render json: { error: error.message }, status: :bad_request
  end

  # 転送・リレー経由の活動では作者を取りに行かないので、手元に無い作者はドメインだけで確かめる
  def check_if_sender_blocked
    return unless @target_actor&.local? && (@sender || forwarded_activity?)

    if @target_actor.blocking?(@sender)
      log_blocked_activity('Blocked actor')
      head :forbidden
    elsif @target_actor.domain_blocking?(author_domain)
      log_blocked_activity('Domain blocked actor', "(#{author_domain})")
      head :forbidden
    end
  end

  def log_blocked_activity(prefix, suffix = '')
    Rails.logger.info "🚫 #{prefix} #{ActivityPubOrigin.value_or_id(@activity['actor'])} #{suffix} " \
                      "tried to send #{@activity['type']} to #{@target_actor.ap_id}"
  end
end
