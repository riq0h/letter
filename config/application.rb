require_relative 'boot'

# .envの読み込み。.envを読めないとき(コンテナの中から、ホストのほかのユーザだけが読める.envを
# 見ている場合)や無いときは、composeのenv_fileなどで渡された環境変数だけで動く。
# dotenvは config/boot.rb がRailsより先に読み込んでいるので、dotenvのRailtie(.envを確かめずに開く)は
# どの起動経路でも入らない。読むのは.envだけで、すでにある環境変数は上書きしない
env_file = File.expand_path('../.env', __dir__)
Dotenv.load(env_file) if File.readable?(env_file)

require 'rails'
# Pick the frameworks you want:
require 'active_model/railtie'
require 'active_job/railtie'
require 'active_record/railtie'
require 'active_storage/engine'
require 'action_controller/railtie'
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
