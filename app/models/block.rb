# frozen_string_literal: true

class Block < ApplicationRecord
  include ApIdGeneration
  include SelfReferenceValidation

  belongs_to :actor, class_name: 'Actor'
  belongs_to :target_actor, class_name: 'Actor'

  validates :actor_id, uniqueness: { scope: :target_actor_id }
  validates :ap_id, presence: true, uniqueness: true

  # コールバック
  after_create :send_block_activity, if: :should_send_block_activity?
  after_create :withdraw_feature_authorizations
  after_create :forget_notification_requests, if: -> { actor.local? }
  after_destroy :send_unblock_activity, if: :should_send_unblock_activity?

  def unblock!
    destroy
  end

  private

  def should_send_block_activity?
    # ローカルユーザが外部ユーザをブロックする場合のみ送信
    actor&.local? && target_actor && !target_actor.local?
  end

  def should_send_unblock_activity?
    # どちらかのアカウントごと消すとき(アカウントの関連として消すとき)は送らない。
    # このサーバのアカウントならアカウントの削除を送る。他サーバのアカウントのデータを消すときも、
    # ブロックの取り消しは送らない(Mastodonと同じ)
    return false if destroyed_by_association

    # 削除前の状態を保存
    @actor_was_local = actor&.local?
    @target_actor_was_remote = target_actor && !target_actor.local?

    # ローカルユーザが外部ユーザのブロックを解除する場合のみ送信
    @actor_was_local && @target_actor_was_remote
  end

  # ブロックした相手のコレクションに載ることへの同意は、取り消して相手のサーバに伝える
  # (MastodonのBlockService#handle_collectionsと同じ)。相手にブロックされたときは、相手の側で
  # コレクションから外されるので、同意の記録を消すだけにする
  def withdraw_feature_authorizations
    if actor.local?
      actor.feature_authorizations.given_to(target_actor).find_each(&:revoke!)
    elsif target_actor.local?
      target_actor.feature_authorizations.given_to(actor).destroy_all
    end
  end

  # ブロックした相手の、絞り込んだ通知のリクエストと受け入れの記録を消す
  def forget_notification_requests
    NotificationRequest.forget_senders!(actor, target_actor)
  end

  def send_block_activity
    Rails.logger.info "📤 Creating Block activity for block #{id}"

    SendBlockJob.perform_later(self)
  end

  def send_unblock_activity
    Rails.logger.info '📤 Creating Undo Block activity for unblock'

    # 削除前の情報を使用してUndo活動を送信
    SendUnblockJob.perform_later(
      actor.ap_id,
      target_actor.ap_id,
      target_actor.inbox_url,
      block_ap_id: ap_id
    )
  end
end
