# frozen_string_literal: true

require 'ipaddr'
require 'resolv'

# SSRF（Server-Side Request Forgery）防止モジュール
# 全てのアウトバウンドHTTPクライアントでincludeして使用する。
# ここの ssrf_safe_url? ・ validate_url_for_ssrf! は、送る前に早めに断るための確認。実際の接続は
# OutboundHttp が、名前を引いて確かめたアドレスそのものへ行う
module SsrfProtection
  extend ActiveSupport::Concern

  # 接続しないアドレス。MastodonのPrivateAddressCheckが拒む範囲(一覧のCIDRと、IPAddrの private?・
  # loopback?・link_local? にあたる範囲)をすべて含む。NAT64・6to4・Teredoは、埋め込まれたIPv4を調べずに
  # 範囲ごと拒む(Mastodonと同じ)。IPv4射影・IPv4互換のアドレスも範囲ごと拒む(Mastodonは中のIPv4で判定する)
  PRIVATE_RANGES = [
    IPAddr.new('0.0.0.0/8'),       # このネットワーク
    IPAddr.new('10.0.0.0/8'),
    IPAddr.new('100.64.0.0/10'),   # 共有アドレス(CGNAT・tailscaleなど)
    IPAddr.new('127.0.0.0/8'),
    IPAddr.new('169.254.0.0/16'),  # リンクローカル
    IPAddr.new('172.16.0.0/12'),
    IPAddr.new('192.0.0.0/24'),    # IETFのプロトコル用
    IPAddr.new('192.0.2.0/24'),    # 文書用
    IPAddr.new('192.88.99.0/24'),  # 6to4のリレー
    IPAddr.new('192.168.0.0/16'),
    IPAddr.new('198.18.0.0/15'),   # ベンチマーク用
    IPAddr.new('198.51.100.0/24'), # 文書用
    IPAddr.new('203.0.113.0/24'),  # 文書用
    IPAddr.new('224.0.0.0/4'),     # マルチキャスト
    IPAddr.new('240.0.0.0/4'),     # 予約(ブロードキャストを含む)
    IPAddr.new('::/96'),           # 未指定・ループバック・IPv4互換
    IPAddr.new('::ffff:0:0/96'),   # IPv4射影
    IPAddr.new('64:ff9b::/96'),    # NAT64
    IPAddr.new('64:ff9b:1::/48'),  # ローカル用のNAT64
    IPAddr.new('100::/64'),        # 破棄用
    IPAddr.new('2001::/32'),       # Teredo
    IPAddr.new('2001:10::/28'),    # ORCHID
    IPAddr.new('2001:20::/28'),    # ORCHIDv2
    IPAddr.new('2001:db8::/32'),   # 文書用
    IPAddr.new('2002::/16'),       # 6to4
    IPAddr.new('3fff::/20'),       # 文書用
    IPAddr.new('fc00::/7'),        # ユニークローカル
    IPAddr.new('fe80::/10'),       # リンクローカル
    IPAddr.new('ff00::/8')         # マルチキャスト
  ].freeze

  # 転送を追う回数(Mastodonの3回の2倍)
  SAFE_GET_MAX_REDIRECTS = 6
  REDIRECT_STATUSES = [301, 302, 303, 307, 308].freeze

  private

  # URLがSSRF攻撃に利用される可能性があるかチェック
  def ssrf_safe_url?(url)
    uri = URI.parse(url.to_s)
    return false unless %w[http https].include?(uri.scheme)
    return false if uri.host.blank?

    !dangerous_host?(uri.host)
  rescue URI::InvalidURIError
    false
  end

  # ホスト名が危険（プライベートIP、localhost等）かチェック
  def dangerous_host?(host)
    return true if host.blank?

    # 名前が指すアドレスを確かめる
    resolved_ips = resolve_host(host)
    return true if resolved_ips.empty?

    resolved_ips.any? { |ip| private_ip?(ip) }
  rescue StandardError
    true # エラーが発生した場合は安全側に倒す
  end

  def resolve_host(host)
    # 直接IPアドレスの場合はそのまま返す
    begin
      return [IPAddr.new(host)]
    rescue IPAddr::InvalidAddressError
      # ドメイン名の場合はDNS解決
    end

    Resolv.getaddresses(host).map { |addr| IPAddr.new(addr) }
  rescue Resolv::ResolvError
    []
  end

  def private_ip?(ip)
    ip = IPAddr.new(ip.to_s) unless ip.is_a?(IPAddr)
    PRIVATE_RANGES.any? { |range| range.include?(ip) }
  rescue IPAddr::InvalidAddressError
    true
  end

  # URLのSSRF安全性を検証し、危険な場合はログ出力して false を返す
  def validate_url_for_ssrf!(url)
    unless ssrf_safe_url?(url)
      Rails.logger.warn "🛡️ SSRF protection: blocked request to #{url}"
      return false
    end
    true
  end

  # 転送を自分で追いながらGETする。転送先も含めて各段のURLを確かめ、内部のアドレスへは行かない
  # (Mastodonと同じ)。各段の接続は、確かめたアドレスそのものへ行う(OutboundHttp)。
  # 確かめられないURLに当たったとき、転送が多すぎるときはnilを返す。
  # 本文が max_body_size を超えると OutboundHttp::BodyTooLargeError(truncate: true なら読めた分を返す)
  def ssrf_safe_get(url, **)
    ssrf_safe_get_with_url(url, **)&.first
  end

  # ssrf_safe_get と同じだが、応答と一緒に、その応答を返したURL(転送をたどった後のURL)を返す。
  # 応答が得られなければ nil
  def ssrf_safe_get_with_url(url, headers: {}, timeout: OutboundHttp::READ_TIMEOUT, open_timeout: timeout, **)
    current = url.to_s

    (SAFE_GET_MAX_REDIRECTS + 1).times do
      return nil unless validate_url_for_ssrf!(current)

      response = OutboundHttp.get(current, headers: headers, open_timeout: open_timeout, read_timeout: timeout, **)
      location = response.headers['location'] if REDIRECT_STATUSES.include?(response.code)
      return [response, current] if location.blank?

      current = OutboundUrl.join(current, location).to_s
    end

    Rails.logger.warn "🛡️ Too many redirects: #{url}"
    nil
  rescue OutboundHttp::BlockedAddressError => e
    Rails.logger.warn "🛡️ SSRF protection: #{e.message}"
    nil
  end

  module ClassMethods
    def ssrf_safe_url?(url)
      new_instance = allocate
      new_instance.send(:ssrf_safe_url?, url)
    end
  end
end
