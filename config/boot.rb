ENV["BUNDLE_GEMFILE"] ||= File.expand_path("../Gemfile", __dir__)

require "bundler/setup" # Set up gems listed in the Gemfile.
# bootsnap のキャッシュは tmp/bootsnap に置く(bootsnap がこのディレクトリの下に bootsnap を足す)。
# コンテナの起動時に entrypoint が tmp/cache の古いファイルを消すので、その外に置いて再起動をまたいで使う
ENV["BOOTSNAP_CACHE_DIR"] ||= File.expand_path("../tmp", __dir__)

require "bootsnap/setup" # Speed up boot time by caching expensive operations.

# dotenvは、Railsを読み込む前にここで読み込む。Rails::Railtieが定義された後に読み込むと
# (bin/rails server は、config/application.rb より先にRailsを読み込む)、dotenvのRailtieも入り、
# .envを読めるかどうかを確かめずに開く。.envの読み込みは config/application.rb が行う
require "dotenv"
