# frozen_string_literal: true

# 転送されたアクティビティ(HTTP署名の主≠actor)の扱い。
# 転送者の署名は「転送者が送った」ことしか証明せず、actor本人が書いたことは証明しない。
# Mastodonは本人の署名(LD署名・FEP-8b32)を検証できない転送を破棄する。letterはそれらの
# 署名検証を持たないため、本文は使わず次のように扱う:
# - Create: 投稿を元のサーバから取り直して取り込む(リプライ転送の取りこぼしを防ぐ)
# - 購読しているリレーが中継したAnnounce: ブーストされた投稿だけを元のサーバから取り直して取り込む
#   (ブースト自体は本人のものと確かめられないので記録しない)
# - 「送るだけ」のリレーが中継したもの: リレーを理由には受け取らず、ほかのサーバからの転送と同じに扱う
#   (Mastodonの Relay.may_forward_to_mastodon と同じ)。Createは、届いた内容のかぎりでこちらのだれとも
#   関わりが無ければ、元のサーバへ取りに行かない
# - 手元にある投稿のUpdate/Delete: 元のサーバで今の状態を確かめて反映する(ApplyForwardedChangeJob)
# - それ以外(Like/Follow、手元にない投稿やアカウントのUpdate/Delete等): 本人の操作と確認できないので無視する
# 作者(actor)は受信の処理の中では取りに行かない。手元に無い作者は、作者のURIのホストでドメインブロックだけを確かめる
module ForwardedActivityHandling
  extend ActiveSupport::Concern
  include SubscribedRelays

  private

  def forwarded_activity?
    @forwarded_by.present?
  end

  # 活動の作者を、userがブロック(アカウントかドメインを)しているか。手元にある作者は、ハンドルのドメインと
  # id のホストの両方で確かめる。手元に無い作者は個別にはブロックしえないので、作者のURIのホストの
  # ドメインブロックだけを確かめる
  def author_blocked_by?(user)
    user.blocking?(@sender) || user.domain_blocking?(@sender || author_domain)
  end

  def author_domain
    @sender&.domain&.downcase.presence || ActivityPubOrigin.host_of(ActivityPubOrigin.value_or_id(@activity['actor']))
  end

  def handle_forwarded_activity
    forwarding_relay.accept_on_relayed_activity! if forwarding_relay&.pending?

    object_uri = ActivityPubOrigin.value_or_id(@activity['object'])
    actor_uri = ActivityPubOrigin.value_or_id(@activity['actor'])

    if %w[Create Announce].include?(@activity['type']) && object_uri && ActivityPubObject.exists?(ap_id: object_uri)
      Rails.logger.info "🔀 Forwarded #{@activity['type']} by #{@forwarded_by}: #{object_uri} is already here"
    elsif @activity['type'] == 'Create' && object_uri && actor_uri && unrelated_post_from_send_only_relay?
      Rails.logger.info "🔀 Ignored Create relayed by send-only relay #{@forwarded_by}: #{object_uri} concerns nobody here"
    elsif @activity['type'] == 'Create' && object_uri && actor_uri
      FetchForwardedObjectJob.perform_later(object_uri, actor_uri, receiving_relay&.id)
      Rails.logger.info "🔀 Forwarded Create by #{@forwarded_by}: fetching #{object_uri} from its origin"
    elsif @activity['type'] == 'Announce' && object_uri && receiving_relay
      FetchForwardedObjectJob.perform_later(object_uri, nil, receiving_relay.id)
      Rails.logger.info "🔀 Relayed boost by #{actor_uri}: fetching #{object_uri} from its origin"
    elsif @activity['type'] == 'Announce' && object_uri && forwarding_relay
      Rails.logger.info "🔀 Ignored boost by #{actor_uri} relayed by send-only relay #{@forwarded_by}: #{object_uri}"
    elsif %w[Update Delete].include?(@activity['type']) && actor_uri && held_remote_object?(object_uri)
      ApplyForwardedChangeJob.perform_later(@activity['type'], object_uri, actor_uri)
      Rails.logger.info "🔀 Forwarded #{@activity['type']} by #{@forwarded_by}: checking #{object_uri} at its origin"
    else
      Rails.logger.info "🔀 Ignored forwarded #{@activity['type']} by #{@forwarded_by} (cannot verify #{actor_uri})"
    end

    head :accepted
  end

  def held_remote_object?(object_uri)
    object_uri.present? && ActivityPubObject.exists?(ap_id: object_uri, local: false)
  end

  # 中継したのが購読している(承認待ちを含む)リレーなら、そのリレー
  def forwarding_relay
    return @forwarding_relay if defined?(@forwarding_relay)

    @forwarding_relay = subscribed_relays.find { |relay| relay.actor_uri == @forwarded_by }
  end

  # 中継したリレーのうち、中継を受け取る向き(双方向)のもの
  def receiving_relay
    forwarding_relay if forwarding_relay&.bidirectional?
  end

  # 「送るだけ」のリレーが中継した投稿で、届いた内容のかぎりでは、こちらのだれとも関わりが無いか
  def unrelated_post_from_send_only_relay?
    forwarding_relay.present? && receiving_relay.nil? && !CreateActivityOrganizer.concerns_local_accounts?(@activity, @sender)
  end
end
