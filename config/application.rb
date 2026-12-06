require_relative 'boot'

# 環境変数の明示的な読み込み。.envを読めないとき(コンテナの中から、ホストのほかのユーザだけが
# 読める.envを見ている場合)は、composeのenv_fileなどで渡された環境変数だけで動く。
# dotenvはRailsより先に読み込むので、dotenv-railsのRailtie(.envを無条件に開く)は入らない
env_file = File.expand_path('../.env', __dir__)
require 'dotenv'
Dotenv.load(env_file) if File.readable?(env_file)

require 'rails'
# Pick the frameworks you want:
require 'active_model/railtie'
require 'active_job/railtie'
require 'active_record/railtie'
require 'active_storage/engine'
require 'action_controller/railtie'
require 'action_mailer/railtie'
require 'action_mailbox/engine'
require 'action_text/engine'
require 'action_view/railtie'
# require 'action_cable/engine'
# require "rails/test_unit/railtie"

# Require the gems listed in Gemfile, including any gems
# you've limited to :test, :development, or :production.
Bundler.require(*Rails.groups)

module Letter
  class Application < Rails::Application
    # Initialize configuration defaults for originally generated Rails version.
    config.load_defaults 8.0

    # Please, add to the `ignore` list any other `lib` subdirectories that do
    # not contain `.rb` files, or that should not be reloaded or eager loaded.
    # Common ones are `templates`, `generators`, or `middleware`, for example.
    # lib/letter_manager は管理ツール(bin/letter_manager.rb)と rake タスクが require して使う。
    # Rails を読み込まずに使うファイルもあるので、自動読み込みの対象にしない
    config.autoload_lib(ignore: %w[assets tasks middleware letter_manager persistent_logger.rb trusted_proxy_list.rb host_allowlist.rb])

    # 大きすぎるJSONの本文は、Railsが読んで解析する前に断る
    require_relative '../lib/middleware/json_body_size_limit'
    config.middleware.insert_before 0, JsonBodySizeLimit

    # Configuration for the application, engines, and railties goes here.
    #
    # These settings can be overridden in specific environments using the files
    # in config/environments, which are processed later.
    #
    config.time_zone = "Asia/Tokyo"
    # config.eager_load_paths << Rails.root.join("extras")

    # Don't generate system test files.
    config.generators.system_tests = nil
    config.active_record.schema_format = :sql

    # カスタムエラーページを使用
    # config.exceptions_app = self.routes
  end
end
