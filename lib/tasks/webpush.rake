# frozen_string_literal: true

require_relative '../letter_manager/vapid_keys'

namespace :webpush do
  # Rails を初期化しない(データベースや .env が無くても、セットアップの前に使える)
  desc 'Generate a VAPID key pair for Web Push and print the two lines for .env'
  task :generate_vapid_key do # rubocop:disable Rails/RakeEnvironment
    # サーバが読む形式(PEMをBase64にした1行)で出す。管理ツールの「VAPIDキー生成」と同じ鍵になる
    LetterManager::VapidKeys.generate.each { |name, value| puts "#{name}=#{value}" }
  end
end
