ENV["BUNDLE_GEMFILE"] ||= File.expand_path("../Gemfile", __dir__)

require "bundler/setup" # Set up gems listed in the Gemfile.
# bootsnap のキャッシュは tmp/bootsnap に置く(bootsnap がこのディレクトリの下に bootsnap を足す)。
# コンテナの起動時に entrypoint が tmp/cache の古いファイルを消すので、その外に置いて再起動をまたいで使う
ENV["BOOTSNAP_CACHE_DIR"] ||= File.expand_path("../tmp", __dir__)

require "bootsnap/setup" # Speed up boot time by caching expensive operations.
