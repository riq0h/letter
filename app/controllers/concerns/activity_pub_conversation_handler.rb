# frozen_string_literal: true

module ActivityPubConversationHandler
  extend ActiveSupport::Concern

  private

  def handle_direct_message_conversation(object, object_data)
    Rails.logger.info "💬 Processing DM conversation for #{object.id}"

    # 宛先が1つだけのときに配列にしない実装がある(Mastodonの as_array と同じ受け取り方)
    to_addresses = Array.wrap(object_data['to']).grep(String)
    local_recipients = find_local_recipients_from_addresses(to_addresses)

    if local_recipients.empty?
      Rails.logger.warn '⚠️ No local recipients found for DM'
      return
    end

    # 通知の方針で絞り込む・作らない相手からのDMは、会話にも入れない(リクエストを受け入れたときに入れる。
    # MastodonのNotifyServiceは、絞り込まなかった通知のときだけ会話に入れる)
    local_recipients = local_recipients.select { |recipient| accepts_direct_message?(object, recipient) }
    return if local_recipients.empty?

    create_conversation_for_dm(object, local_recipients)
  end

  def accepts_direct_message?(object, recipient)
    NotificationScreening.new(recipient: recipient, sender: object.actor, type: 'mention', status: object).verdict == :accept
  end

  def find_local_recipients_from_addresses(to_addresses)
    local_actors = []

    to_addresses.each do |address|
      next unless local_address?(address)

      actor = Actor.find_by(ap_id: address, local: true)
      local_actors << actor if actor
    end

    local_actors
  end

  def local_address?(address)
    address.start_with?(Rails.application.config.activitypub.base_url)
  end

  def create_conversation_for_dm(object, local_recipients)
    participants = [object.actor] + local_recipients
    conversation = Conversation.find_or_create_for_actors(participants)

    object.update!(conversation: conversation)
    conversation.update_last_status!(object)

    Rails.logger.info "💬 DM conversation updated: #{conversation.id}"
  end
end
