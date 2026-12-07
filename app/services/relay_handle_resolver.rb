# frozen_string_literal: true

# リレーのハンドル(@relay@relay.example)から、リレーのアクターと受信箱を決める
# (Mastodonの ActivityPub::FetchRelayService と同じ)。
# - WebFingerでアクターを見つけ、アクターの文書を取得する(文書のidと取得元の一致は取得の側で確かめる)
# - アクターの種類は Application か Service に限る(type が配列なら、アカウントの種類のうち最初のもので決める)
# - 受信箱は、アクターの文書の inbox を使う(共有の受信箱 endpoints.sharedInbox は使わない)
# - ハンドルと違う名前のアクターが返ったときは、そのアクターのサーバにも問い合わせて確かめる
# 決められないときは、画面に出す理由を持つ Error を上げる
class RelayHandleResolver
  include SsrfProtection

  class Error < StandardError; end

  RELAY_ACTOR_TYPES = %w[Application Service].freeze
  # 画面に出す文に入れる、入力や相手のサーバの値の長さの上限(文はクッキーのセッションに入る)
  MESSAGE_VALUE_LENGTH = 200

  Result = Struct.new(:handle, :actor_uri, :inbox_url)

  # user@domain がそろった表記か(先頭の @ は付いていてもよい)
  def self.handle?(entry)
    AccountIdentifier.parse_handle(entry).present?
  end

  def call(entry)
    identifier = AccountIdentifier.parse_handle(entry)
    raise Error, I18n.t('relays.handle.invalid') unless identifier

    @handle = "@#{identifier}".truncate(MESSAGE_VALUE_LENGTH)
    raise Error, I18n.t('relays.handle.local', handle: @handle) if identifier.domain.casecmp?(local_domain)

    actor_data = fetch_actor(identifier.to_s)
    raise Error, I18n.t('relays.handle.not_found', handle: @handle) unless actor_data

    confirm_relay_actor!(actor_data)
    confirm_named!(actor_data, identifier)
    Result.new(@handle, actor_data['id'], inbox_of(actor_data))
  end

  private

  def local_domain
    Rails.application.config.activitypub.domain.to_s
  end

  # WebFingerで見つけたアクターの文書。見つからない・取得できないときは nil
  def fetch_actor(acct)
    data = WebFingerService.new.fetch_actor_data(acct)
    data if data.is_a?(Hash) && data['id'].is_a?(String) && data['id'].present?
  end

  def confirm_relay_actor!(actor_data)
    return if RELAY_ACTOR_TYPES.include?(ActorFetcher.actor_type_of(actor_data['type']))

    raise Error, I18n.t('relays.handle.not_a_relay', handle: @handle, type: shown_type(actor_data['type']))
  end

  def shown_type(type)
    shown = ActorFetcher.actor_type_of(type) || Array(type).first.to_s
    shown.presence&.truncate(MESSAGE_VALUE_LENGTH) || I18n.t('relays.handle.unknown_type')
  end

  def inbox_of(actor_data)
    inbox = actor_data['inbox']
    return inbox if inbox.is_a?(String) && validate_url_for_ssrf!(inbox)

    raise Error, I18n.t('relays.handle.no_inbox', handle: @handle)
  end

  # 入力されたドメインのサーバは、ほかのサーバのアクターを答えることもできる。
  # アクター自身の名前でそのサーバに問い合わせ、同じアクターが返るときだけ採用する
  def confirm_named!(actor_data, identifier)
    username = actor_data['preferredUsername'].to_s
    host = actor_host(actor_data['id'])
    return if username.casecmp?(identifier.username) && host.casecmp?(identifier.domain)
    return if username.present? && host.present? && fetch_actor("#{username}@#{host}")&.dig('id') == actor_data['id']

    raise Error, I18n.t('relays.handle.unconfirmed', handle: @handle, actor: actor_data['id'].truncate(MESSAGE_VALUE_LENGTH))
  end

  def actor_host(actor_uri)
    URI.parse(actor_uri).host.to_s
  rescue URI::InvalidURIError
    ''
  end
end
