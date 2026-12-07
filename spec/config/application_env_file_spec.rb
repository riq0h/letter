# frozen_string_literal: true

require 'spec_helper'
require 'fileutils'
require 'open3'
require 'rbconfig'
require 'tmpdir'

# config/application.rb の.envの扱い。.envを読めなくても、渡された環境変数だけで起動できること
RSpec.describe 'config/application.rb' do # rubocop:disable RSpec/DescribeClass
  let(:app_root) { File.expand_path('../..', __dir__) }
  let(:report) do
    <<~'RUBY'
      puts "railtie=#{defined?(Dotenv::Rails).inspect} probe=#{ENV.fetch("LETTER_ENV_PROBE", nil).inspect}"
    RUBY
  end

  around do |example|
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, 'config'))
      %w[config/application.rb config/boot.rb].each { |file| FileUtils.cp(File.join(app_root, file), File.join(dir, file)) }
      # config/application.rb は lib のファイル(ミドルウェアなど)も読む
      FileUtils.cp_r(File.join(app_root, 'lib'), dir)
      Dir.chdir(dir) { example.run }
    end
  end

  def boot(env = {})
    child_env = { 'BUNDLE_GEMFILE' => File.join(app_root, 'Gemfile'), 'RAILS_ENV' => 'test', 'LETTER_ENV_PROBE' => nil }
    Open3.capture2e(child_env.merge(env), RbConfig.ruby, '-e', "#{load_application}; #{report}")
  end

  shared_examples 'an application that boots with or without .env' do
    it 'boots with the environment it was given when .env cannot be read' do
      skip 'rootはどのファイルも読める' if Process.uid.zero?

      File.write('.env', "LETTER_ENV_PROBE=from-file\n")
      File.chmod(0o000, '.env')

      output, status = boot('LETTER_ENV_PROBE' => 'from-environment')

      expect(status).to be_success, output
      expect(output).to include('railtie=nil probe="from-environment"')
    end

    it 'reads .env when it can' do
      File.write('.env', "LETTER_ENV_PROBE=from-file\n")

      output, status = boot

      expect(status).to be_success, output
      expect(output).to include('railtie=nil probe="from-file"')
    end

    it 'boots without .env' do
      output, status = boot('LETTER_ENV_PROBE' => 'from-environment')

      expect(status).to be_success, output
      expect(output).to include('railtie=nil probe="from-environment"')
    end
  end

  # bin/jobs・config.ru・Rakefile・テストの順序
  context 'when the application is loaded first' do
    let(:load_application) { 'require File.join(Dir.pwd, "config/application")' }

    it_behaves_like 'an application that boots with or without .env'
  end

  # bin/rails server の順序。config/boot.rb の後、アプリケーションより先にRailsが読み込まれる
  # (runner・console などは、アプリケーションが先)
  context 'when Rails is loaded between config/boot.rb and the application' do
    let(:load_application) do
      'require File.join(Dir.pwd, "config/boot"); require "rails"; require File.join(Dir.pwd, "config/application")'
    end

    it_behaves_like 'an application that boots with or without .env'
  end
end
