# frozen_string_literal: true

# リレーに購読を申し込む(Followを送る)。申し込みのidと承認待ちの状態は、送る前に記録する
# (MastodonのRelay#enable!と同じ順序)。リレーが受け取ってすぐに承認(Accept)を返し、それがこちらの
# 送信の終わる前に届いても、受け取る側(RelayActivityHandling)がこの申し込みへの応答だと分かる
class RelayFollowService
  include ActivityPubHelper
  include RelayActorManagement

  def call(relay)
    @relay = relay
    @local_actor = local_actor

    # 拒否されたリレーにも申し込み直せる
    return false unless @local_actor && (@relay&.idle? || @relay&.rejected?)

    begin
      remember_relay_actor
      follow_activity = create_follow_activity
      previous = @relay.slice(:state, :follow_activity_id, :followed_at)
      @relay.update!(state: 'pending', follow_activity_id: follow_activity['id'], followed_at: Time.current, last_error: nil)
      handle_follow_result(follow_activity, previous)
    rescue StandardError => e
      handle_error(e)
    end
  end

  private

  # リレーのアクターを取得できたら、その実際のURIを覚える(導出したURIと違う場合に備える)。
  # 取得できなくても、入力された受信箱へ申し込みを送る。
  # /actor 以外にアクターを置くリレーは、申し込みへの応答(Accept)の送り主から覚える(RelayActivityHandling)
  def remember_relay_actor
    relay_actor_data = fetch_activitypub_object(@relay.actor_uri)
    actor_id = relay_actor_data['id'] if relay_actor_data.is_a?(Hash)
    unless actor_id.is_a?(String) && actor_id.present?
      Rails.logger.warn "⚠️ Could not fetch the relay actor #{@relay.actor_uri}; sending the Follow anyway"
      return
    end

    @relay.update_column(:actor_uri, actor_id) if @relay.read_attribute(:actor_uri) != actor_id
  rescue StandardError => e
    Rails.logger.warn "⚠️ Could not fetch the relay actor #{@relay.actor_uri}: #{e.message}"
  end

  def handle_follow_result(follow_activity, previous)
    result = deliver_activity(follow_activity, @relay.inbox_url)
    return true if result && result[:success]

    error_msg = result ? result[:error] : 'Follow アクティビティの送信に失敗しました'
    withdraw_follow(follow_activity, previous, error_msg)
    # 送信が失敗と報告されても(応答を読む途中のタイムアウトなど)、その間にリレーが承認していれば購読は始まっている
    @relay.accepted?
  end

  # 送れなかった申し込みは、送る前の状態に戻し、もう一度申し込めるようにする。送っている間にリレーの
  # 応答が届いて状態が変わっていたら(承認・拒否)、そちらを残す。断られたリレーに戻したら、承認待ちにしたときに
  # 取り下げた「断られた」というお知らせを出し直す
  def withdraw_follow(follow_activity, previous, error_msg)
    restored = Relay.where(id: @relay.id, state: 'pending', follow_activity_id: follow_activity['id'])
                    .update_all(previous.merge(last_error: error_msg, updated_at: Time.current))
    @relay.reload
    Announcement.relay_rejected(@relay) if restored.positive? && @relay.rejected?
  end

  def handle_error(error)
    Rails.logger.error "Relay follow error: #{error.message}"
    # 保存できなかった変更(承認待ちにする途中で失敗したときなど)は捨て、失敗の理由だけを残す
    @relay.restore_attributes
    @relay.update!(last_error: error.message)
    false
  end

  def create_follow_activity
    activity_id = "#{@local_actor.ap_id}#follows/relay/#{SecureRandom.hex(16)}"

    {
      '@context' => Rails.application.config.activitypub.context_url,
      'id' => activity_id,
      'type' => 'Follow',
      'actor' => @local_actor.ap_id,
      'object' => 'https://www.w3.org/ns/activitystreams#Public',
      'to' => ['https://www.w3.org/ns/activitystreams#Public']
    }
  end
end
