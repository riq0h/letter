# frozen_string_literal: true

require 'ipaddr'

# X-Forwarded-For から接続元を読むときに信頼するプロキシの一覧を作る。
# Railsの既定(ループバックとプライベートの範囲。nginxからコンテナへのブリッジもここに入る)に、
# 環境変数 TRUSTED_PROXY_IP(Mastodonと同じ名前。カンマか空白で区切ったIPアドレスかCIDR)の範囲を足す。
# Cloudflare など手前のプロキシの範囲を入れると、request.remote_ip がそのプロキシではなく実際の接続元になる。
# Mastodonは既定を置き換えるが、ここでは足す(ブリッジのアドレスを入れ忘れると、全員が同じ接続元に見えるため)
module TrustedProxyList
  module_function

  def build(value)
    ActionDispatch::RemoteIp::TRUSTED_PROXIES + parse(value)
  end

  # 読めない項目は飛ばして警告を出す(起動を止めない)
  def parse(value)
    value.to_s.split(/[\s,]+/).reject(&:empty?).filter_map do |item|
      IPAddr.new(item)
    rescue IPAddr::Error
      warn "TRUSTED_PROXY_IP: #{item.inspect} はIPアドレスとして読めないので無視します"
      nil
    end
  end
end
