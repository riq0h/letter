# frozen_string_literal: true

# 受け付けるHostヘッダの一覧(config.hostsに渡す)。このサーバのドメイン(ACTIVITYPUB_DOMAIN)と、
# ALTERNATE_DOMAINSに「,」区切りで並べた別名だけを通す
module HostAllowlist
  # ヘルスチェックのパス。コンテナの中からlocalhost宛てに呼ばれる
  EXCLUDED_PATHS = %w[/up].freeze

  module_function

  def hosts(env = ENV)
    names = [env['ACTIVITYPUB_DOMAIN'], *env['ALTERNATE_DOMAINS'].to_s.split(',')]
    # ドメインにポートが付いていても(localhost:3002など)、照合するのはホスト名
    names.map { |name| name.to_s.strip.sub(/:\d+\z/, '') }.reject(&:empty?).uniq
  end

  def excluded?(request)
    EXCLUDED_PATHS.include?(request.path)
  end
end
