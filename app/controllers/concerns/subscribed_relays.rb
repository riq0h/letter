# frozen_string_literal: true

# 購読している(承認待ちを含む)リレー。受信した活動の送り主・中継したサーバがリレーかを見分けるのに使う。
# 1回の受信の中では1度だけ読む
module SubscribedRelays
  extend ActiveSupport::Concern

  private

  def subscribed_relays
    @subscribed_relays ||= Relay.subscribed.to_a
  end
end
