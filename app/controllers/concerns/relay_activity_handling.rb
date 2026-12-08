# frozen_string_literal: true

# 購読しているリレー自身が送ってくる活動(購読の承認・拒否と、投稿の中継)の扱い。共有inboxと
# 個人のinboxのどちらに届いても同じに扱う。
# リレーが他人の活動をそのまま中継してきたもの(署名はリレー、actorは別人)は、転送と同じく
# ForwardedActivityHandlingで扱う(ActivityPubVerification#verify_signature)
module RelayActivityHandling
  extend ActiveSupport::Concern
  include SubscribedRelays

  private

  # 送り主が、購読している(承認待ちを含む)リレーならそのリレー
  def sending_relay
    return @sending_relay if defined?(@sending_relay)

    relays = subscribed_relays
    @sending_relay = relays.find { |relay| relay.actor_uri == relay_sender_uri } || relay_answered_by_sender(relays)
  end

  def relay_sender_uri
    ActivityPubOrigin.value_or_id(@activity['actor'])
  end

  # アクターのURIがまだ分からないリレー(/actor 以外にアクターを置くもの)からの、購読の申し込みへの応答。
  # 申し込み(Follow)のidで見分ける(Mastodonと同じ)。送り主はリレーの受信箱と同じホストのアクターに限る
  def relay_answered_by_sender(relays)
    return nil unless %w[Accept Reject].include?(@activity['type'])

    follow_id = ActivityPubOrigin.value_or_id(@activity['object'])
    return nil if follow_id.blank?

    relays.find { |relay| relay.follow_activity_id == follow_id && ActivityPubOrigin.same_host?(relay_sender_uri, relay.inbox_url) }
  end

  def handle_relay_activity
    case @activity['type']
    when 'Accept' then handle_relay_accept
    when 'Reject' then handle_relay_reject
    when 'Announce' then handle_relay_announce
    else
      Rails.logger.info "🔀 Ignored #{@activity['type']} from relay #{sending_relay.domain}"
    end

    head :accepted
  end

  # 応答した送り主を、リレーのアクターとして覚える(以後の中継は、このアクターで見分ける)
  def handle_relay_accept
    return unless answers_relay_follow?

    sending_relay.update!(state: 'accepted', last_error: nil, actor_uri: relay_sender_uri)
    Rails.logger.info "✅ Relay follow accepted: #{sending_relay.inbox_url}"
  end

  def handle_relay_reject
    return unless answers_relay_follow?

    sending_relay.update!(state: 'rejected', last_error: 'Follow request rejected by relay',
                          follow_activity_id: nil, followed_at: nil)
    Announcement.relay_rejected(sending_relay)
    Rails.logger.info "❌ Relay follow rejected: #{sending_relay.inbox_url}"
  end

  # こちらの購読の申し込み(Follow)への応答か。リレーは申し込みを丸ごと埋め込んで返すことが多い
  def answers_relay_follow?
    ActivityPubOrigin.value_or_id(@activity['object']) == sending_relay.follow_activity_id
  end

  # リレーが投稿を中継してきた。本文はリレーの署名しか無く作者本人のものと確かめられないので、
  # 元のサーバから取り直して取り込む。「送るだけ」のリレーが中継した投稿は受け取らない
  # (Mastodonの Relay.may_forward_to_mastodon と同じ)
  def handle_relay_announce
    sending_relay.accept_on_relayed_activity! if sending_relay.pending?
    object_uri = ActivityPubOrigin.value_or_id(@activity['object'])
    unless sending_relay.bidirectional?
      Rails.logger.info "🔀 Ignored Announce relayed by send-only relay #{sending_relay.domain}: #{object_uri}"
      return
    end

    return if object_uri.blank? || ActivityPubObject.exists?(ap_id: object_uri)

    FetchForwardedObjectJob.perform_later(object_uri, nil, sending_relay.id)
  end
end
