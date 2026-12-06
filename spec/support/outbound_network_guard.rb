# frozen_string_literal: true

require 'ipaddr'
require 'net/http'
require 'resolv'

# テストから外のサーバへつながない。
# - 名前の問い合わせ(Resolv.getaddresses)は、このホスト自身の名前のほかは外へ出さず、
#   「引けない名前」として空の答えを返す。アプリは引けない名前へ接続しないので、
#   取得の差し替えを忘れたspecは、外へ出ずに「取得できなかった」ときの動きになる
# - HTTPの接続(Net::HTTP)は、このホスト自身のほかは例外にする。アプリの rescue StandardError に
#   飲み込まれないよう、StandardError ではなく Exception を継ぐ
# 外のサーバの応答が要るspecは、OutboundHttp.request・ActivityPubHttpClient などを差し替えるか、
# Resolv.getaddresses を差し替えたうえで接続の手前までを確かめる
module OutboundNetworkGuard
  class BlockedConnection < Exception; end # rubocop:disable Lint/InheritException

  LOCAL_NAMES = %w[localhost localhost.localdomain].freeze

  def self.local?(host)
    name = host.to_s.downcase.delete_prefix('[').delete_suffix(']')
    return true if LOCAL_NAMES.include?(name)

    IPAddr.new(name).loopback?
  rescue IPAddr::InvalidAddressError
    false
  end

  module NameLookup
    def getaddresses(name)
      OutboundNetworkGuard.local?(name) ? super : []
    end
  end

  module Connection
    private

    def connect
      target = @ipaddr || address
      return super if OutboundNetworkGuard.local?(target)

      raise BlockedConnection, "テストから #{address}:#{port} (#{target}) へ接続しようとした。" \
                               'OutboundHttp.request などを差し替えること'
    end
  end
end

Resolv.singleton_class.prepend(OutboundNetworkGuard::NameLookup)
Net::HTTP.prepend(OutboundNetworkGuard::Connection)
