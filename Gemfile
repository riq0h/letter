# frozen_string_literal: true

# Gemfile
source 'https://rubygems.org'

ruby '4.0.10'

# Rails 8
gem 'bootsnap', require: false
gem 'cgi'
gem 'dotenv-rails'
# Rails 8.1(Active Storage)が求めるのは 1 系。2 系は ruby-vips を依存から外し、vips の既定の動作も変える
gem 'image_processing', '~> 1.2'
gem 'importmap-rails'
# 3 系は、キーが重複したJSONや、ASCII でないバイナリ文字列の書き出しを既定でエラーにする。
# 他サーバから届くJSONの受け取り方が変わるので、2 系にとどめる
gem 'json', '~> 2.21'
gem 'net-imap', '>= 0.5.11'
gem 'ostruct'
gem 'propshaft'
gem 'puma', '>= 5.0'
gem 'rails', '~> 8.1.0'
gem 'sqlite3', '>= 2.1'
gem 'stimulus-rails'
gem 'tailwindcss-rails'
# 4.3.3 以降は既定のフォントの並び(--font-sans)が変わり、ページの見た目が変わる
gem 'tailwindcss-ruby', '< 4.3.3'
gem 'tsort'
gem 'turbo-rails'

# ActivityPub & 連合機能
gem 'addressable'
gem 'httparty'
gem 'json-ld'
gem 'nokogiri'

# 認証
gem 'bcrypt', '~> 3.1.7'
gem 'doorkeeper', '~> 5.7'
gem 'jwt'
gem 'rack-cors'

# Solid
# gem 'solid_cable'
gem 'solid_cache'
gem 'solid_queue'

# ユーティリティ
gem 'aws-sdk-s3', require: false
gem 'blurhash'
gem 'foreman'
gem 'kaminari'
gem 'marcel'
gem 'nanoid'

group :development, :test do
  gem 'brakeman'
  gem 'debug', platforms: %i[mri windows]
  gem 'factory_bot_rails'
  gem 'faker'
  gem 'pry-rails'
  gem 'rspec-rails'
  gem 'rubocop', require: false
  gem 'rubocop-performance', require: false
  gem 'rubocop-rails', require: false
  gem 'rubocop-rspec', require: false
  gem 'shoulda-matchers'
end

group :development do
  gem 'annotate'
  gem 'bullet'
  gem 'listen', '~> 3.3'
  gem 'spring'
  gem 'web-console'
end
