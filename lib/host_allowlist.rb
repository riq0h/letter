# frozen_string_literal: true

# 受け付けるHostヘッダの一覧(config.hostsに渡す)。このサーバのドメイン(ACTIVITYPUB_DOMAIN)と、
# ALTERNATE_DOMAINSに「,」区切りで並べた別名だけを通す
module HostAllowlist
  # ヘルスチェックのパス。コンテナの中からlocalhost宛てに呼ばれる
  EXCLUDED_PATHS = %w[/up].freeze
  # 公開のアセット。中身はどのHost宛てでも同じで、Hostから作るものも無い。
  # 手前のnginxの設定によってはHostが渡らない(上流の名前になる)ので、確かめない
  EXCLUDED_PREFIXES = %w[/assets/].freeze

  module_function

  def hosts(env = ENV)
    names = [env['ACTIVITYPUB_DOMAIN'], *env['ALTERNATE_DOMAINS'].to_s.split(',')]
    # ドメインにポートが付いていても(localhost:3002など)、照合するのはホスト名
    names.map { |name| name.to_s.strip.sub(/:\d+\z/, '') }.reject(&:empty?).uniq
  end

  def excluded?(request)
    path = request.path
    EXCLUDED_PATHS.include?(path) || EXCLUDED_PREFIXES.any? { |prefix| path.start_with?(prefix) }
  end
end
