# frozen_string_literal: true

require 'rails_helper'
require 'open3'
require 'tmpdir'

# 管理ツール(bin/letter_manager.rb)の本体は、本番では Rails を読み込まない素の ruby で動く
# (docker compose … exec web bin/letter_manager.rb)。ほかのテストはこのプロセス(Rails の中)でスクリプトを
# 読み込むので、ActiveSupport や Rails が読み込んだライブラリに頼った書き方に気づけない。
# ここでは素の ruby の子プロセスでスクリプトを読み込み、メニューの操作を1つ行わせる
RSpec.describe 'bin/letter_manager.rb in plain Ruby' do # rubocop:disable RSpec/DescribeClass
  # 入力には answers を順に返し、Rails で行うコードは実行せずに表示する。[出力, 終了状態] を返す
  def run_in_plain_ruby(action, answers)
    Dir.mktmpdir('letter-manager-plain-ruby') do |dir|
      driver = File.join(dir, 'driver.rb')
      File.write(driver, <<~RUBY)
        load #{Rails.root.join('bin/letter_manager.rb').to_s.inspect}
        ANSWERS = #{answers.inspect}
        def safe_gets(_prompt = '') = ANSWERS.shift
        def run_rails_command(code)
          puts code
          'success|0件のキャッシュジョブをキューに追加しました'
        end
        #{action}
      RUBY
      # bundle exec の RUBYOPT(-rbundler/setup)を外し、コンテナで直に起動したときと同じにする。
      # 作業ディレクトリは一時ディレクトリにして、作業ツリーの .env に触れない
      Bundler.with_unbundled_env { Open3.capture2e(RbConfig.ruby, driver, chdir: dir) }
    end
  end

  it 'caches the remote images of a period up to today when the end date is left out' do
    output, status = run_in_plain_ruby(:batch_cache_period_images, ['2026-11-01', '', ''])

    expect(status).to be_success, output
    expect(output).to include('2026-11-01 から 今日 までのリモート画像をキャッシュします')
    # 今日は Rails の中で、サーバのタイムゾーンで決める
    expect(output).to include('end_date = Date.current')
  end

  it 'prints a new VAPID key pair' do
    output, status = run_in_plain_ruby(:generate_vapid_keys, [])

    expect(status).to be_success, output
    expect(output).to match(/^VAPID_PUBLIC_KEY=\S+$/).and match(/^VAPID_PRIVATE_KEY=\S+$/)
  end
end
