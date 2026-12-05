# frozen_string_literal: true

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
      handle_follow_result(follow_activity)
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

  def handle_follow_result(follow_activity)
    result = deliver_activity(follow_activity, @relay.inbox_url)

    if result && result[:success]
      @relay.update!(
        state: 'pending',
        follow_activity_id: follow_activity['id'],
        followed_at: Time.current,
        last_error: nil
      )
      true
    else
      error_msg = result ? result[:error] : 'Follow アクティビティの送信に失敗しました'
      @relay.update!(last_error: error_msg)
      false
    end
  end

  def handle_error(error)
    Rails.logger.error "Relay follow error: #{error.message}"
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
