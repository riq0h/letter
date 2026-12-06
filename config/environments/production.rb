require "active_support/core_ext/integer/time"
require_relative "../../lib/persistent_logger"
require_relative "../../lib/trusted_proxy_list"
require_relative "../../lib/host_allowlist"

Rails.application.configure do
  # Settings specified here will take precedence over those in config/application.rb.

  # Code is not reloaded between requests.
  config.enable_reloading = false

  # Eager load code on boot for better performance and memory savings (ignored by Rake tasks).
  config.eager_load = true

  # Full error reports are disabled.
  config.consider_all_requests_local = false

  # Turn on fragment caching in view templates.
  config.action_controller.perform_caching = true

  # public/ のファイルのキャッシュ。ダイジェスト付きの assets のほかに、名前の変わらないファイル(他のサイトに
  # 貼ってもらう embed.js など)もあるので、Mastodon(Mastodon::Middleware::PublicFileServer)と同じく28日にし、
  # 期限が切れたら確かめ直させる
  config.public_file_server.headers = { "cache-control" => "public, max-age=#{28.days.to_i}, must-revalidate" }

  # Enable serving of images, stylesheets, and JavaScripts from an asset server.
  # config.asset_host = "http://assets.example.com"

  # Store uploaded files - use Cloudflare R2 if S3_ENABLED=true, otherwise local storage
  config.active_storage.service = ENV['S3_ENABLED'] == 'true' ? :cloudflare_r2 : :local
  
  # Set custom host for Active Storage URLs when using Cloudflare R2
  if ENV['S3_ENABLED'] == 'true' && ENV['S3_ALIAS_HOST'].present?
    config.active_storage.resolve_model_to_route = :rails_storage_proxy
  end

  # Assume all access to the app is happening through a SSL-terminating reverse proxy.
  config.assume_ssl = true

  # Force all access to the app over SSL, use Strict-Transport-Security, and use secure cookies.
  config.force_ssl = true

  # Skip http-to-https redirect for the default health check endpoint.
  # config.ssl_options = { redirect: { exclude: ->(request) { request.path == "/up" } } }

  # Strict-Transport-Security は force_ssl(ActionDispatch::SSL)が付ける。max-age=63072000; includeSubDomains に preload を足す
  config.ssl_options = { hsts: { preload: true } }

  # Log to STDOUT with the current request id as a default log tag.
  # コンテナを作り直すとdocker logsは消えるので、永続ボリュームのlog/letter.logにも書く(50MBごとに5世代)。
  # 起動時にentrypointが10MBを超えたlog/<環境名>.logを空にするので、別の名前にする
  config.log_tags = [ :request_id ]
  config.logger   = PersistentLogger.build(STDOUT, Rails.root.join("log/letter.log"), generations: 5, size: 50.megabytes)

  # Change to "debug" to log everything (including potentially personally-identifiable information!)
  config.log_level = ENV.fetch("RAILS_LOG_LEVEL", "info")

  # Prevent health checks from clogging up the logs.
  config.silence_healthcheck_path = "/up"

  # Don't log any deprecations.
  config.active_support.report_deprecations = false

  # Replace the default in-process memory cache store with a durable alternative.
  config.cache_store = :solid_cache_store

  # Replace the default in-process and non-durable queuing backend for Active Job.
  config.active_job.queue_adapter = :solid_queue
  config.solid_queue.connects_to = { database: { writing: :queue } }
  # 停止の合図のあと、実行中のジョブが終わるのを待つ時間(既定は5秒)。docker-compose.prod.yml の
  # stop_grace_period(30秒)より短くする。終わらなかったジョブは手放され、次の起動のあとにやり直す
  config.solid_queue.shutdown_timeout = 25.seconds

  # Ignore bad email addresses and do not raise email delivery errors.
  # Set this to true and configure the email server for immediate delivery to raise delivery errors.
  # config.action_mailer.raise_delivery_errors = false

  # Set host to be used by links generated in mailer templates.
  # Note: ACTIVITYPUB_DOMAIN environment variable is required in production
  domain = ENV.fetch('ACTIVITYPUB_DOMAIN')
  host, port = domain.split(':')
  config.action_mailer.default_url_options = { host: host, port: port&.to_i }

  # Specify outgoing SMTP server. Remember to add smtp/* credentials via rails credentials:edit.
  # config.action_mailer.smtp_settings = {
  #   user_name: Rails.application.credentials.dig(:smtp, :user_name),
  #   password: Rails.application.credentials.dig(:smtp, :password),
  #   address: "smtp.example.com",
  #   port: 587,
  #   authentication: :plain
  # }

  # Enable locale fallbacks for I18n (makes lookups for any locale fall back to
  # the I18n.default_locale when a translation cannot be found).
  config.i18n.fallbacks = true

  # Do not dump schema after migrations.
  config.active_record.dump_schema_after_migration = false

  # Only use :id for inspections in production.
  config.active_record.attributes_for_inspect = [ :id ]

  # 手前のプロキシ(Cloudflare など)の範囲を TRUSTED_PROXY_IP で足す(lib/trusted_proxy_list.rb)
  config.action_dispatch.trusted_proxies = TrustedProxyList.build(ENV['TRUSTED_PROXY_IP']) if ENV['TRUSTED_PROXY_IP'].present?

  # カスタムデフォルトヘッダー（X-Frame-Optionsは個別に設定）。
  # X-XSS-Protection は 0 にして、古いブラウザのXSSフィルタを止める(RailsとMastodonの既定と同じ。
  # フィルタ自体が情報漏えいに使われるため)。Strict-Transport-Security は ssl_options で指定する
  config.action_dispatch.default_headers = {
    'X-Content-Type-Options' => 'nosniff',
    'X-XSS-Protection' => '0',
    'Referrer-Policy' => 'strict-origin-when-cross-origin',
    'X-Permitted-Cross-Domain-Policies' => 'none',
    'Permissions-Policy' => 'geolocation=(), microphone=(), camera=(), payment=(), usb=()'
  }

  # 受け付けるHostヘッダを、このサーバのドメインに限る(Mastodonのconfig/initializers/1_hosts.rbと同じ)。
  # ページングのLinkヘッダやog:urlなどはリクエストのHostから作るので、ほかのHostは403で断る。
  # 別名でも受けるときは、ALTERNATE_DOMAINSに「,」区切りで並べる
  config.hosts.concat(HostAllowlist.hosts)
  # コンテナの中からのヘルスチェック(Hostはlocalhost)は確かめない
  config.host_authorization = { exclude: ->(request) { HostAllowlist.excluded?(request) } }
end
