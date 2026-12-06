#!/usr/bin/env ruby
# frozen_string_literal: true

# letter の統合管理ツール。本番では、サーバのコンテナの中で動かす:
#   docker compose -f docker-compose.yml -f docker-compose.prod.yml exec web bin/letter_manager.rb
# サーバとジョブのワーカーの起動・停止は、コンテナの起動コマンド(bin/docker-start)が受け持つので、ここでは行わない。
# アカウントなどの操作は、操作ごとに Rails(bin/rails runner)を起動して lib/letter_manager/operations.rb の
# 決まった操作を行わせ、その結果だけを読む

require 'English'
require 'date'
require 'fileutils'
require 'json'
require 'net/http'
require 'tmpdir'
require 'uri'

APP_ROOT = File.expand_path('..', __dir__)
require File.join(APP_ROOT, 'lib/letter_manager/vapid_keys')

# rails runner で操作の結果を書く行の頭に付ける目印
RESULT_PREFIX = '__LETTER_MANAGER_RESULT__ '
# 本番のサーバを再起動するコマンド(ホストで実行する)
RESTART_COMMAND = 'docker compose -f docker-compose.yml -f docker-compose.prod.yml restart web'

MENU_ACTIONS = {
  'a' => :create_account,
  'b' => :change_password,
  'c' => :delete_account,
  'd' => :create_oauth_token,
  'e' => :show_status,
  'f' => :generate_vapid_keys,
  'g' => :migrate_to_r2,
  'h' => :manage_remote_image_cache,
  'i' => :process_follow_csv
}.freeze

VAPID_PROBLEMS = {
  'missing' => '設定されていません(Web Push は使えません)',
  'unreadable' => 'サーバが読める形式(PEMをBase64にした1行)ではありません。f) で作り直してください',
  'not_private' => 'VAPID_PRIVATE_KEY が秘密鍵ではありません',
  'mismatch' => 'VAPID_PUBLIC_KEY が VAPID_PRIVATE_KEY と対になっていません'
}.freeze

def print_header(message)
  puts '========================================'
  puts message
  puts '========================================'
end

def print_success(message)
  puts "✓ #{message}"
end

def print_warning(message)
  puts "⚠️ #{message}"
end

def print_error(message)
  puts "❌ #{message}"
end

def print_info(message)
  puts "ℹ️ #{message}"
end

def show_logo
  puts ''
  puts ' ██╗      ███████╗ ████████╗ ████████╗ ███████╗ ██████╗'
  puts ' ██║      ██╔════╝ ╚══██╔══╝ ╚══██╔══╝ ██╔════╝ ██╔══██╗'
  puts ' ██║      █████╗      ██║       ██║    █████╗   ██████╔╝'
  puts ' ██║      ██╔══╝      ██║       ██║    ██╔══╝   ██╔══██╗'
  puts ' ███████╗ ███████╗    ██║       ██║    ███████╗ ██║  ██║'
  puts ' ╚══════╝ ╚══════╝    ╚═╝       ╚═╝    ╚══════╝ ╚═╝  ╚═╝'
  puts ''
end

def show_menu
  print_header '統合管理メニュー'
  puts ''
  puts 'アカウント管理:'
  puts '  a) アカウント作成'
  puts '  b) パスワード変更'
  puts '  c) アカウント削除'
  puts '  d) OAuthトークン生成'
  puts ''
  puts 'システム管理:'
  puts '  e) 状態の確認'
  puts '  f) VAPIDキー生成'
  puts '  g) ローカルの画像をR2に移行する'
  puts '  h) リモート画像キャッシュ管理'
  puts ''
  puts 'データ管理:'
  puts '  i) CSVファイルからフォロー'
  puts ''
  puts '  x) 終了'
  puts ''
end

# 環境変数読み込み。.envを読めないとき(コンテナの中から、ホストのほかのユーザだけが読める.envを
# 見ている場合など)は、このプロセスに渡されている環境変数を使う
def load_env_vars
  return {} unless File.exist?('.env')
  return ENV.to_h unless File.readable?('.env')

  env_vars = {}
  File.readlines('.env').each do |line|
    line = line.strip
    next if line.empty? || line.start_with?('#')

    key, value = line.split('=', 2)
    env_vars[key] = value if key && value
  end
  env_vars
end

# rails runnerに渡す環境変数。.envの値は子プロセスの環境として渡し、コマンドラインには並べない
# (コマンドラインは同じホストのほかのユーザからpsで読める)
def rails_child_env
  env = { 'RAILS_ENV' => ENV['RAILS_ENV'] || 'development' }
  load_env_vars.each do |key, value|
    next unless key.match?(/\A[A-Za-z_][A-Za-z0-9_]*\z/)

    env[key] = value.sub(/\A(["'])(.*)\1\z/, '\2')
  end
  env
end

# Railsの中でコードを実行し、[コードが $stdout に書いた内容, 終了状態, Railsのログ] を返す。
# コードの $stdout はファイル記述子3のパイプにつなぎ、Railsのログとは分けて読む(本番のログは標準出力に出て、
# 起動時の「ActivityPub configured …」「VAPID keys configured …」などが混ざる)。ログと標準エラー出力は
# 一時ファイルに書き、失敗したときに末尾を見せる。ブロックを渡すと、$stdout の行を1行ずつ渡す。
# コードと値(PARAMS)は、実行するユーザだけが読める一時ディレクトリのファイルで渡し、終わったら消す。
# 値をコードの文字列に埋め込まない
def rails_runner(code, params: nil, env: {})
  Dir.mktmpdir('letter_manager') do |dir|
    prelude = +"$stdout = IO.new(3, 'w')\n$stdout.sync = true\n"
    if params
      params_file = File.join(dir, 'params.json')
      File.write(params_file, JSON.dump(params), perm: 0o600)
      prelude << "require 'json'\nPARAMS = JSON.parse(File.read(#{params_file.inspect}))\n"
    end
    script = File.join(dir, 'script.rb')
    File.write(script, prelude + code, perm: 0o600)
    log_file = File.join(dir, 'rails.log')

    output = +''
    status = nil
    reader, writer = IO.pipe
    reader.set_encoding(Encoding::UTF_8)
    begin
      pid = Process.spawn(rails_child_env.merge(env), 'bin/rails', 'runner', script,
                          3 => writer, out: [log_file, 'w', 0o600], err: %i[child out], chdir: APP_ROOT)
      writer.close
      reader.each_line do |line|
        output << line
        yield line if block_given?
      end
      _, status = Process.wait2(pid)
    ensure
      writer.close unless writer.closed?
      reader.close
      # 途中で中断した(Ctrl-C など)ときも、子プロセスの終わりは受け取っておく
      Process.detach(pid) if pid && status.nil?
    end
    [output, status, File.exist?(log_file) ? File.read(log_file) : '']
  end
end

# Railsの中でコードを実行し、コードが表示した内容を返す
def run_rails_command(code)
  output, = rails_runner(code)
  output.strip
end

# 管理ツールの操作(lib/letter_manager/operations.rb)を、Railsの中で1つ行う。値は名前つきで渡し、
# 結果のハッシュを返す。操作の途中経過の行は、そのまま表示する。
# 結果を読めなかったときは、'error' に理由を、'log' にRailsのログの末尾を入れて返す
def run_operation(name, params = {})
  code = <<~RUBY
    require #{File.join(APP_ROOT, 'lib/letter_manager/operations').inspect}
    result = begin
      LetterManager::Operations.call(PARAMS['name'], PARAMS['params'], progress: ->(text) { puts text })
    rescue StandardError => e
      { 'error' => "\#{e.class}: \#{e.message}" }
    end
    payload = begin
      JSON.generate(result)
    rescue JSON::GeneratorError, EncodingError => e
      JSON.generate('error' => "結果を書き出せませんでした: \#{e.class}")
    end
    puts "#{RESULT_PREFIX}\#{payload}"
  RUBY

  result = nil
  _, status, log = rails_runner(code, params: { 'name' => name, 'params' => params }) do |line|
    if line.start_with?(RESULT_PREFIX)
      result = JSON.parse(line.delete_prefix(RESULT_PREFIX))
    else
      puts line
    end
  end
  return result if result

  { 'error' => "Railsでの実行に失敗しました(終了コード: #{status&.exitstatus.inspect})", 'log' => log.lines.last(20).join }
end

# 操作が失敗したことを、理由とRailsのログの末尾とともに表示する
def operation_failed(result)
  print_error(result['error'] || "予期しない結果です: #{result.inspect}")
  return if result['log'].to_s.strip.empty?

  puts 'Railsのログ(末尾):'
  puts result['log']
end

def display_name_or_unset(account)
  account['display_name'].to_s.empty? ? '未設定' : account['display_name']
end

def print_accounts(accounts)
  accounts.each do |account|
    puts "  - ID: #{account['id']}, ユーザ名: #{account['username']} (#{display_name_or_unset(account)}), " \
         "作成日: #{account['created_at']}"
  end
end

# このサーバのアカウントの一覧。調べられなかったときは理由を表示して nil
def fetch_local_accounts
  result = run_operation('local_accounts')
  return result['accounts'] if result['accounts']

  operation_failed(result)
  nil
end

# このサーバにそのユーザ名のアカウントがあるか。調べられなかったときは理由を表示して nil
def local_actor_exists?(username)
  result = run_operation('account_exists', 'username' => username)
  return result['exists'] == true if result.key?('exists')

  operation_failed(result)
  nil
end

# 新しいユーザ名を尋ねる。入力が途切れたら nil
def ask_new_username
  loop do
    username = safe_gets('ユーザ名 (英数字とアンダースコアのみ): ')
    return nil unless username

    if username.empty?
      print_error 'ユーザ名は必須です'
    elsif !username.match?(/\A[a-zA-Z0-9_]+\z/)
      print_error 'ユーザ名は英数字とアンダースコアのみ使用できます'
      print_info "入力された文字: '#{username}'"
    else
      return username
    end
  end
end

# 新しいパスワードを2回尋ねる。入力が途切れたら nil
def ask_new_password(prompt = 'パスワード (8文字以上): ')
  loop do
    password = safe_gets(prompt)
    return nil unless password

    if password.length < 8
      print_error 'パスワードは8文字以上である必要があります'
      next
    end

    confirmation = safe_gets('パスワードを再入力: ')
    return nil unless confirmation
    return password if password == confirmation

    print_error 'パスワードが一致しません'
  end
end

# a. アカウント作成。letter は1人で使うサーバなので、このサーバのアカウントが無いときだけ作る
def create_account
  puts ''
  print_header 'アカウント作成'
  puts ''

  accounts = fetch_local_accounts
  return unless accounts

  unless accounts.empty?
    print_warning 'このサーバのアカウントは、すでにあります'
    print_accounts(accounts)
    puts ''
    print_info 'letter は1人で使うサーバなので、アカウントは1つだけ作れます'
    print_info '作り直すときは、先に「c) アカウント削除」で今のアカウントを消してください'
    return
  end

  print_info 'アカウント情報を入力してください:'
  puts ''
  username = ask_new_username
  return unless username

  password = ask_new_password
  return unless password

  display_name = safe_gets('表示名 (オプション): ') || ''
  note = safe_gets('プロフィール (オプション): ') || ''

  puts ''
  print_info '入力内容を確認してください:'
  puts "  ユーザ名: #{username}"
  puts "  表示名: #{display_name.empty? ? '未設定' : display_name}"
  puts "  プロフィール: #{note.empty? ? '未設定' : note}"
  puts ''
  answer = safe_gets('この内容でアカウントを作成しますか? (y/N): ')
  return unless answer&.downcase == 'y'

  puts ''
  print_info 'アカウントを作成中...'
  result = run_operation('create_account', 'username' => username, 'password' => password,
                                           'display_name' => display_name, 'note' => note)
  case result['status']
  when 'created'
    account = result['account']
    print_success 'アカウントが正常に作成されました!'
    puts ''
    print_info 'アカウント詳細:'
    puts "  ユーザ名: #{account['username']}"
    puts "  表示名: #{display_name_or_unset(account)}"
    puts "  ActivityPub ID: #{account['ap_id']}"
    puts "  WebFinger: @#{account['acct']}"
  when 'limit'
    print_error 'このサーバのアカウントがすでにあるので、作成しませんでした'
    print_accounts([result['account']])
  when 'invalid'
    print_error "アカウント作成に失敗しました: #{result['errors'].join(', ')}"
  else
    operation_failed(result)
  end
end

# b. パスワード変更
def change_password
  puts ''
  print_header 'パスワード変更'

  username = safe_gets('ユーザ名を入力してください: ')
  return if username.nil? || username.empty?

  exists = local_actor_exists?(username)
  return if exists.nil?

  unless exists
    print_error "ユーザ '#{username}' が見つかりません"
    return
  end

  password = ask_new_password('新しいパスワード (8文字以上): ')
  return unless password

  puts ''
  print_info 'パスワードを変更中...'
  result = run_operation('change_password', 'username' => username, 'password' => password)
  case result['status']
  when 'changed'
    print_success 'パスワードを変更しました'
    print_info 'Web(/login)のログインはすべて終了しました。新しいパスワードでログインし直してください'
    revoke_app_access(username)
  when 'not_found'
    print_error "ユーザ '#{username}' が見つかりません"
  when 'invalid'
    print_error "パスワード変更に失敗しました: #{result['errors'].join(', ')}"
  else
    operation_failed(result)
  end
end

# アプリの連携(アクセストークン)をまとめて失効させる。トークンの漏えいを疑ってパスワードを変えた
# ときは、ここで失効させないと、漏れたトークンは使えるまま残る
def revoke_app_access(username)
  puts ''
  print_info '連携中のアプリのアクセストークンは、まだ有効です'
  print_info '失効させると、すべてのアプリでログインし直しが必要になります'
  answer = safe_gets('すべてのアクセストークンを失効させますか？ (y/N): ')
  return unless answer && answer.downcase == 'y'

  result = run_operation('revoke_access', 'username' => username)
  if result['status'] == 'revoked'
    print_success "#{result['count']}件のアクセストークンを失効させ、プッシュ通知の購読を削除しました"
  else
    print_error 'アクセストークンの失効に失敗しました'
    operation_failed(result) if result['error']
  end
end

# c. アカウント削除
def delete_account
  puts ''
  print_header 'アカウント削除'

  identifier = safe_gets('削除するアカウントのユーザ名またはIDを入力してください: ').to_s.strip
  if identifier.empty?
    print_error 'ユーザ名またはIDが入力されていません'
    return false
  end

  print_info "アカウントを探しています: #{identifier}"
  delete_account_by_identifier(identifier)
end

# 指定(ユーザ名、または数字だけならID)から、このサーバのアカウントを探し、確かめてから消す
def delete_account_by_identifier(identifier)
  target = run_operation('deletion_target', 'identifier' => identifier.to_s)
  case target['status']
  when 'found'
    confirm_and_delete_account(target['account'])
  when 'not_found'
    print_error 'アカウントが見つかりません'
    print_info 'このサーバのアカウント:'
    target['accounts'].empty? ? puts('  ありません') : print_accounts(target['accounts'])
    false
  else
    operation_failed(target)
    false
  end
end

def confirm_and_delete_account(account)
  puts ''
  print_warning '削除対象のアカウント詳細:'
  puts "  ID: #{account['id']}"
  puts "  ユーザ名: #{account['username']}"
  puts "  表示名: #{display_name_or_unset(account)}"
  puts "  作成日: #{account['created_at']}"
  puts "  投稿数: #{account['statuses_count']}"
  puts "  フォロー数: #{account['following_count']}"
  puts "  フォロワー数: #{account['followers_count']}"
  puts ''

  print_error '⚠️ 重要な警告 ⚠️'
  puts 'この操作により以下のデータが完全に削除されます:'
  puts '  • アカウント情報（プロフィール、設定等）'
  puts '  • 投稿したすべての内容'
  puts '  • フォロー・フォロワー関係'
  puts '  • お気に入り、ブックマーク'
  puts '  • 通知履歴'
  puts '  • OAuthトークン'
  puts '  • その他すべての関連データ'
  puts 'フォロワーなどのサーバには、アカウントの削除を送ります'
  puts ''
  print_error 'この操作は取り消すことができません！'
  puts ''

  answer = safe_gets('本当にこのアカウントを削除しますか？ (yes/no): ')
  return false unless answer&.downcase == 'yes'

  puts ''
  print_warning '最終確認です。'
  answer = safe_gets("確実に削除を実行するため 'DELETE' と正確に入力してください: ")
  return false unless answer == 'DELETE'

  puts ''
  print_info 'アカウントを削除しています...'
  print_info '投稿の多いアカウントでは、数分かかることがあります'
  perform_account_deletion(account['id'])
end

# アカウントを削除する(確認は済んでいる)。投稿や関係を消し、フォロワーなどのサーバにアカウントの削除を送る
# (LocalAccountDeletionService)。途中で失敗しても、もう一度実行すれば残りを消せる
def perform_account_deletion(account_id)
  result = run_operation('delete_account', 'id' => account_id)
  case result['status']
  when 'deleted'
    print_success "アカウント '#{result['username']}' とすべての関連レコードを削除しました"
    print_info "アカウントの削除を、フォロワーなどのサーバ(#{result['inbox_count']}か所)に送りました"
    print_info "残りのローカルアカウント数: #{result['remaining']}"
    true
  when 'not_found'
    print_error 'アカウントが見つかりません'
    false
  else
    operation_failed(result)
    print_info 'もう一度削除を実行すると、残りを削除します'
    false
  end
end

# d. OAuthトークン生成
def create_oauth_token
  puts ''
  print_header 'OAuth トークン生成'
  puts ''
  print_info 'APIアクセス用のOAuthトークンを生成します(作成済みで有効なものがあれば、それを表示します)'
  puts ''

  loop do
    username = safe_gets('ユーザ名を入力してください: ')
    return if username.nil? || username.empty?

    unless username.match?(/\A[a-zA-Z0-9_]+\z/)
      print_error 'ユーザ名は英数字とアンダースコアのみ使用できます'
      print_info "入力された文字: '#{username}'"
      next
    end

    puts ''
    print_info "ユーザ '#{username}' 用のOAuthトークンを生成中..."
    result = run_operation('oauth_token', 'username' => username)
    case result['status']
    when 'created', 'exists'
      return print_oauth_token(result)
    when 'not_found'
      print_error "ユーザ '#{username}' が見つかりません"
      print_info 'このサーバのアカウント:'
      result['accounts'].empty? ? puts('  ありません。まずアカウントを作成してください') : print_accounts(result['accounts'])
      puts ''
    else
      return operation_failed(result)
    end
  end
end

def print_oauth_token(token)
  if token['status'] == 'created'
    print_success 'OAuth トークンが正常に作成されました！'
  else
    print_warning '既存のOAuthトークンが見つかりました'
  end
  base_url = token['base_url']

  puts ''
  print_header '生成されたOAuthトークン情報'
  puts ''
  print_info 'アプリケーション詳細:'
  puts "  名前: #{token['app_name']}"
  puts "  クライアントID: #{token['client_id']}"
  puts "  クライアントシークレット: #{token['client_secret']}"
  puts ''
  print_info '🔑 アクセストークン（重要！）:'
  puts "  #{token['token']}"
  puts ''
  print_info 'トークン詳細:'
  puts "  スコープ: #{token['scopes']}"
  puts "  ユーザ: #{token['username']}"
  puts "  作成日時: #{token['created_at']}"
  puts ''
  print_header 'API使用例'
  puts ''
  print_info '📋 よく使用されるAPIコマンド（コピーして使用してください）:'
  puts ''
  puts '# アカウント情報確認'
  puts "curl -H \"Authorization: Bearer #{token['token']}\" \\"
  puts "     \"#{base_url}/api/v1/accounts/verify_credentials\""
  puts ''
  puts '# 投稿作成'
  puts 'curl -X POST \\'
  puts "     -H \"Authorization: Bearer #{token['token']}\" \\"
  puts '     -H "Content-Type: application/json" \\'
  puts "     -d '{\"status\":\"Hello from API!\",\"visibility\":\"public\"}' \\"
  puts "     \"#{base_url}/api/v1/statuses\""
  puts ''
  puts '# アバター画像設定'
  puts 'curl -X PATCH \\'
  puts "     -H \"Authorization: Bearer #{token['token']}\" \\"
  puts '     -F "avatar=@/path/to/image.png" \\'
  puts "     \"#{base_url}/api/v1/accounts/update_credentials\""
  puts ''
  print_warning '⚠️ このトークンは秘密情報です。安全に保管してください。'
  puts ''
  print_success 'OAuthトークンの生成が完了しました！'
end

# e. 状態の確認。サーバが実際に使っている設定と、データベース・ジョブ・キャッシュ・VAPIDの鍵・Webサーバを調べる
def show_status
  puts ''
  print_header '状態の確認'
  puts ''
  print_info '確認しています...'

  report = run_operation('status')
  return operation_failed(report) if report['error']

  print_status_config(report['config'])
  print_status_databases(report['databases'])
  print_status_jobs(report['jobs'])
  print_status_cache(report['cache'])

  puts ''
  print_info 'Web Push(VAPIDの鍵):'
  problem = report.dig('vapid', 'problem')
  puts problem ? "  ⚠️ #{VAPID_PROBLEMS.fetch(problem, problem)}" : '  正常'

  puts ''
  print_info 'Webサーバ:'
  puts "  #{health_check_url}: #{http_status(health_check_url)}"

  puts ''
  print_info 'このサーバのアカウント:'
  report['accounts'].empty? ? puts('  ありません') : print_accounts(report['accounts'])

  puts ''
  print_info "サーバの再起動は、ホストで行います: #{RESTART_COMMAND}"
end

def print_status_config(config)
  puts ''
  print_info '設定(サーバが使っている値):'
  puts "  環境: #{config['environment']}"
  puts "  ドメイン: #{config['domain']}"
  puts "  ベースURL: #{config['base_url']}"
  puts "  ファイルの保存先: #{config['storage']}"
end

def print_status_databases(databases)
  puts ''
  print_info 'データベース:'
  databases.each do |name, check|
    puts "  #{name}: #{check['ok'] ? '正常' : "⚠️ 異常 (#{check['error']})"}"
  end
end

def print_status_jobs(jobs)
  puts ''
  print_info 'ジョブ:'
  return puts("  ⚠️ 確認できませんでした (#{jobs['error']})") if jobs['error']

  workers = jobs['processes'].fetch('Worker', 0)
  puts "  動いているワーカー: #{workers}#{'  ⚠️ ジョブが処理されていません' if workers.zero?}"
  puts "  プロセス: #{jobs['processes'].map { |kind, count| "#{kind} #{count}" }.join(', ')}" unless jobs['processes'].empty?
  puts "  実行待ち: #{jobs['ready']}件, 予定: #{jobs['scheduled']}件, 失敗: #{jobs['failed']}件"
end

def print_status_cache(cache)
  puts ''
  print_info 'キャッシュ:'
  line = "  #{cache['store']}"
  line += " (#{cache['entries']}件)" if cache['entries']
  line += "  ⚠️ 異常 (#{cache['error']})" if cache['error']
  puts line
end

# コンテナのヘルスチェックと同じ、このサーバの /up
def health_check_url
  "http://localhost:#{ENV['PORT'] || load_env_vars['PORT'] || 3000}/up"
end

def http_status(url)
  uri = URI(url)
  response = Net::HTTP.start(uri.host, uri.port, open_timeout: 5, read_timeout: 5) { |http| http.get(uri.request_uri) }
  "応答あり (#{response.code})"
rescue StandardError => e
  "⚠️ 応答なし (#{e.class})"
end

# f. VAPIDキー生成。サーバが読む形式の鍵を作る(rails webpush:generate_vapid_key と同じ)
def generate_vapid_keys
  puts ''
  print_header 'VAPID キーペア生成'
  puts ''

  keys = LetterManager::VapidKeys.generate
  print_header '生成されたVAPIDキーペア'
  keys.each { |name, value| puts "#{name}=#{value}" }
  puts ''

  if !File.exist?('.env')
    print_info '.envファイルがありません。.env に上の2行を書いてください'
  elsif File.readable?('.env') && File.writable?('.env')
    response = safe_gets('.envファイルのVAPIDキーを、この鍵に置き換えますか？ (y/N): ')
    if response && response.downcase == 'y'
      File.write('.env.backup', File.read('.env'), perm: 0o600)
      File.chmod(0o600, '.env.backup')
      print_info '.envファイルのバックアップを作成しました: .env.backup'
      File.write('.env', LetterManager::VapidKeys.replace_in_env(File.read('.env'), keys))
      print_success '.envファイルを更新しました'
    end
  else
    print_info 'このユーザからは .env を書き換えられません。ホストで .env の VAPID_PUBLIC_KEY と VAPID_PRIVATE_KEY を、上の2行に置き換えてください'
  end

  puts ''
  print_header '注意事項'
  puts '- VAPIDキーを変更すると、既存のプッシュ通知の購読は使えなくなります(アプリで通知を設定し直します)'
  puts '- 新しい鍵は、サーバを起動し直すと使われます。Docker では .env を読み直すために、ホストでコンテナを作り直します'
  puts '  (docker compose -f docker-compose.yml -f docker-compose.prod.yml up -d。restart では .env を読み直しません)'
  puts '- これらのキーは安全に保管してください'
  puts ''
  print_success 'VAPIDキーの生成が完了しました！'
end

# g. ローカルの画像をR2に移行する(Cloudflare R2 移行)
def migrate_to_r2
  puts ''
  print_header 'Cloudflare R2 移行'
  puts ''

  env_vars = load_env_vars

  # R2が有効かチェック
  unless env_vars['S3_ENABLED'] == 'true'
    print_error 'Cloudflare R2が無効になっています'
    print_info '移行を実行するには、.envファイルでS3_ENABLED=trueに設定してください'
    return
  end

  # 必要なR2設定をチェック
  missing_config = []
  %w[S3_ENDPOINT S3_BUCKET R2_ACCESS_KEY_ID R2_SECRET_ACCESS_KEY].each do |key|
    missing_config << key if env_vars[key].nil? || env_vars[key].empty?
  end

  if missing_config.any?
    print_error "以下の設定が不足しています: #{missing_config.join(', ')}"
    print_info '設定を確認してから再度実行してください'
    return
  end

  print_success 'Cloudflare R2設定確認完了'
  puts ''
  print_info "エンドポイント: #{env_vars['S3_ENDPOINT']}"
  print_info "バケット: #{env_vars['S3_BUCKET']}"
  puts ''

  # 移行統計を取得
  print_info '現在のファイル状況を確認中...'

  stats_code = <<~RUBY
    total_local = ActiveStorage::Blob.where(service_name: ['local', nil]).count
    total_r2 = ActiveStorage::Blob.where(service_name: 'cloudflare_r2').count

    puts "total_local|\#{total_local}"
    puts "total_r2|\#{total_r2}"
  RUBY

  result = run_rails_command(stats_code)

  local_total = result.lines.find { |l| l.start_with?('total_local|') }&.split('|', 2)&.last&.strip.to_i
  r2_total = result.lines.find { |l| l.start_with?('total_r2|') }&.split('|', 2)&.last&.strip.to_i

  puts ''
  print_info 'ファイル状況:'
  puts "  ローカル合計: #{local_total}"
  puts "  R2合計: #{r2_total}"
  puts ''

  if local_total.zero?
    print_success '移行対象のローカルファイルはありません'
    return
  end

  # 移行を確認
  print 'これらのファイルをCloudflare R2に移行しますか？ (y/N): '
  confirmation = gets.chomp

  return unless confirmation.downcase == 'y'

  puts ''
  print 'バッチサイズを入力してください (10-200, デフォルト: 50): '
  batch_size = gets.chomp
  batch_size = batch_size.empty? ? 50 : batch_size.to_i

  if batch_size < 10 || batch_size > 200
    print_error 'バッチサイズは10から200の間で指定してください'
    return
  end

  puts ''
  print_info "バッチサイズ: #{batch_size} でR2への移行を開始します..."

  # 移行を実行
  migration_code = <<~RUBY
    begin
      MigrateToR2Job.perform_now(batch_size: #{batch_size})
      puts 'success|移行が正常に完了しました'
    rescue => e
      puts "error|移行に失敗しました: \#{e.message}"
    end
  RUBY

  migration_result = run_rails_command(migration_code)
  status_line = migration_result.lines.find { |l| l.include?('|') }

  if status_line
    status, message = status_line.strip.split('|', 2)

    puts ''
    if status == 'success'
      print_success message

      # 最終統計を取得
      final_result = run_rails_command(stats_code)
      final_local = final_result.lines.find { |l| l.start_with?('total_local|') }&.split('|', 2)&.last&.strip.to_i
      final_r2 = final_result.lines.find { |l| l.start_with?('total_r2|') }&.split('|', 2)&.last&.strip.to_i

      puts ''
      print_info '移行後の状況:'
      puts "  ローカル: #{final_local}"
      puts "  R2: #{final_r2}"
    else
      print_error message
    end
  else
    print_error '移行結果の解析に失敗しました'
  end

  puts ''
  print_header 'Cloudflare R2 移行完了'
end

# h. リモート画像キャッシュ管理
def manage_remote_image_cache
  puts ''
  print_header 'リモート画像キャッシュ管理'
  puts ''

  # 現在の統計を取得
  print_info 'キャッシュ統計を取得中...'

  stats_code = <<~RUBY
    # リモート画像の統計
    total_remote = MediaAttachment.joins(:actor)
                                 .where(actors: { local: false })
                                 .where.not(remote_url: nil)
                                 .count

    cached_remote = MediaAttachment.joins(:actor)
                                  .where(actors: { local: false })
                                  .joins('INNER JOIN active_storage_attachments asa ON asa.record_id = media_attachments.id')
                                  .count

    # Solid Cacheエントリ数
    cache_entries = Rails.cache.instance_variable_get(:@data)&.keys&.count { |k| k.to_s.start_with?('remote_image:') } rescue 0

    # Active Storage統計
    total_blobs = ActiveStorage::Blob.where('key LIKE ?', 'img/%').count
    total_blob_size = ActiveStorage::Blob.where('key LIKE ?', 'img/%').sum(:byte_size)

    puts "total_remote|\#{total_remote}"
    puts "cached_remote|\#{cached_remote}"
    puts "cache_entries|\#{cache_entries}"
    puts "total_blobs|\#{total_blobs}"
    puts "total_blob_size|\#{total_blob_size}"
  RUBY

  result = run_rails_command(stats_code)

  total_remote = result.lines.find { |l| l.start_with?('total_remote|') }&.split('|', 2)&.last&.strip.to_i
  cached_remote = result.lines.find { |l| l.start_with?('cached_remote|') }&.split('|', 2)&.last&.strip.to_i
  cache_entries = result.lines.find { |l| l.start_with?('cache_entries|') }&.split('|', 2)&.last&.strip.to_i
  total_blobs = result.lines.find { |l| l.start_with?('total_blobs|') }&.split('|', 2)&.last&.strip.to_i
  total_blob_size = result.lines.find { |l| l.start_with?('total_blob_size|') }&.split('|', 2)&.last&.strip.to_i

  puts ''
  print_info 'リモート画像キャッシュ統計:'
  puts "  リモート画像合計: #{total_remote}"
  puts "  キャッシュ済み: #{cached_remote} (#{cached_remote.positive? ? ((cached_remote.to_f / total_remote) * 100).round(1) : 0}%)"
  puts "  キャッシュエントリ: #{cache_entries}"
  puts "  ストレージ使用量: #{(total_blob_size / 1024.0 / 1024.0).round(2)} MB (#{total_blobs}ファイル)"
  puts ''

  puts '選択してください:'
  puts '1) 最近のリモート画像をキャッシュ (バッチ処理)'
  puts '2) 特定期間の画像をキャッシュ'
  puts '3) キャッシュクリーンアップを実行'
  puts '4) キャッシュ統計の詳細表示'
  puts '5) 戻る'
  puts ''

  choice = safe_gets('選択 (1-5): ')

  case choice
  when '1'
    batch_cache_recent_images
  when '2'
    batch_cache_period_images
  when '3'
    run_cache_cleanup
  when '4'
    show_cache_details
  when '5'
    nil
  else
    print_error '無効な選択です'
  end
end

def batch_cache_recent_images
  puts ''
  print_info '最近のリモート画像をキャッシュします'

  days = safe_gets('過去何日分をキャッシュしますか？ (デフォルト: 7): ')
  days = days.empty? ? 7 : days.to_i

  batch_size = safe_gets('バッチサイズ (10-100, デフォルト: 50): ')
  batch_size = batch_size.empty? ? 50 : batch_size.to_i

  if batch_size < 10 || batch_size > 100
    print_error 'バッチサイズは10から100の間で指定してください'
    return
  end

  puts ''
  print_info "#{days}日以内のリモート画像を#{batch_size}件ずつキャッシュします..."

  cache_code = <<~RUBY
    require 'time'

    target_date = #{days}.days.ago

    # キャッシュ対象の画像を検索
    images_to_cache = MediaAttachment.joins(:actor)
                                    .where(actors: { local: false })
                                    .where.not(remote_url: nil)
                                    .where('media_attachments.created_at >= ?', target_date)
                                    .where.not(id: MediaAttachment.joins('INNER JOIN active_storage_attachments asa ON asa.record_id = media_attachments.id').select(:id))

    total_count = images_to_cache.count
    puts "対象画像: \#{total_count}件"

    if total_count == 0
      puts "キャッシュ対象の画像がありません"
      exit
    end

    cached_count = 0
    failed_count = 0

    images_to_cache.find_each(batch_size: #{batch_size}) do |media|
      begin
        RemoteImageCacheJob.perform_later(media.id)
        cached_count += 1
    #{'    '}
        if cached_count % 10 == 0
          puts "進捗: \#{cached_count}/\#{total_count} 件をキューに追加"
        end
      rescue => e
        failed_count += 1
        puts "エラー: Media \#{media.id} - \#{e.message}"
      end
    end

    puts "success|\#{cached_count}件のキャッシュジョブをキューに追加しました"
    puts "failed|\#{failed_count}"
  RUBY

  result = run_rails_command(cache_code)
  puts result

  status_line = result.lines.find { |l| l.start_with?('success|') }
  if status_line
    message = status_line.split('|', 2).last.strip
    print_success message
    print_info 'バックグラウンドでキャッシュ処理が実行されます'
  else
    print_error 'キャッシュジョブの開始に失敗しました'
  end
end

def batch_cache_period_images
  puts ''
  print_info '特定期間のリモート画像をキャッシュします'

  start_date = safe_gets('開始日 (YYYY-MM-DD): ')
  end_date = safe_gets('終了日 (YYYY-MM-DD, 省略時は今日): ')

  begin
    start_date = Date.parse(start_date)
    end_date = end_date.empty? ? nil : Date.parse(end_date)
  rescue ArgumentError
    print_error '無効な日付形式です'
    return
  end
  # 終了日を省略したときの今日は、Rails の中で、サーバのタイムゾーン(config.time_zone)で決める。
  # このプロセスは Rails を読み込まないので、ここで決めるとコンテナの時計(既定は UTC)の日付になる
  end_date_code = end_date ? "Date.parse('#{end_date}')" : 'Date.current'

  batch_size = safe_gets('バッチサイズ (10-100, デフォルト: 50): ')
  batch_size = batch_size.empty? ? 50 : batch_size.to_i

  puts ''
  print_info "#{start_date} から #{end_date || '今日'} までのリモート画像をキャッシュします..."

  # 同様のキャッシュ処理（日付範囲指定版）
  cache_code = <<~RUBY
    start_date = Date.parse('#{start_date}')
    end_date = #{end_date_code}

    images_to_cache = MediaAttachment.joins(:actor)
                                    .where(actors: { local: false })
                                    .where.not(remote_url: nil)
                                    .where('media_attachments.created_at >= ? AND media_attachments.created_at <= ?', start_date, end_date.end_of_day)
                                    .where.not(id: MediaAttachment.joins('INNER JOIN active_storage_attachments asa ON asa.record_id = media_attachments.id').select(:id))

    total_count = images_to_cache.count
    puts "対象画像: \#{total_count}件"

    cached_count = 0
    images_to_cache.find_each(batch_size: #{batch_size}) do |media|
      RemoteImageCacheJob.perform_later(media.id)
      cached_count += 1
    #{'  '}
      if cached_count % 10 == 0
        puts "進捗: \#{cached_count}/\#{total_count} 件をキューに追加"
      end
    end

    puts "success|\#{cached_count}件のキャッシュジョブをキューに追加しました"
  RUBY

  result = run_rails_command(cache_code)
  puts result

  status_line = result.lines.find { |l| l.start_with?('success|') }
  return unless status_line

  message = status_line.split('|', 2).last.strip
  print_success message
end

def run_cache_cleanup
  puts ''
  print_warning '期限切れキャッシュとファイルをクリーンアップします'
  puts ''

  answer = safe_gets('クリーンアップを実行しますか？ (y/N): ')
  return unless answer&.downcase == 'y'

  print_info 'キャッシュクリーンアップをジョブとして積んでいます...'

  # その場では実行せず、ワーカーに任せる。毎時の実行(config/recurring.yml)と同じく同時実行の制限を受け、
  # 実行中の回があれば、それが終わってから実行される。同じファイルを2か所から同時に消さない
  cleanup_code = <<~RUBY
    begin
      CacheCleanupJob.perform_later
      puts "success|キャッシュクリーンアップを積みました。ワーカーが順に実行し、結果はログ(CacheCleanupJob)に出ます"
    rescue => e
      puts "error|キャッシュクリーンアップを積めませんでした: \#{e.message}"
    end
  RUBY

  result = run_rails_command(cleanup_code)
  status_line = result.lines.find { |l| l.start_with?('success|', 'error|') }
  return unless status_line

  status, message = status_line.strip.split('|', 2)
  status == 'success' ? print_success(message) : print_error(message)
end

def show_cache_details
  puts ''
  print_header 'キャッシュ詳細統計'

  details_code = <<~RUBY
    # 詳細統計を取得
    puts "=== リモート画像統計 ==="

    # 日付別統計
    recent_stats = MediaAttachment.joins(:actor)
                                 .where(actors: { local: false })
                                 .where.not(remote_url: nil)
                                 .where('media_attachments.created_at >= ?', 30.days.ago)
                                 .group('DATE(media_attachments.created_at)')
                                 .count

    puts "過去30日の日別リモート画像数:"
    recent_stats.sort.last(7).each do |date, count|
      puts "  \#{date}: \#{count}件"
    end

    puts ""
    puts "=== キャッシュ統計 ==="

    # ドメイン別統計
    domain_stats = MediaAttachment.joins(:actor)
                                 .joins('INNER JOIN active_storage_attachments asa ON asa.record_id = media_attachments.id')
                                 .where(actors: { local: false })
                                 .group('actors.domain')
                                 .count

    puts "ドメイン別キャッシュ数 (上位10):"
    domain_stats.sort_by { |_, count| -count }.first(10).each do |domain, count|
      puts "  \#{domain}: \#{count}件"
    end

    puts ""
    puts "=== ストレージ使用量 ==="

    size_stats = ActiveStorage::Blob.where('key LIKE ?', 'img/%')
                                   .group('DATE(created_at)')
                                   .sum(:byte_size)

    puts "日別ストレージ使用量 (過去7日):"
    size_stats.sort.last(7).each do |date, size|
      puts "  \#{date}: \#{(size / 1024.0 / 1024.0).round(2)} MB"
    end
  RUBY

  result = run_rails_command(details_code)
  puts result
end

# i. CSVファイルからフォロー。Mastodon の「フォロー」の書き出し(following_accounts.csv)を読み、
# このサーバのアカウントでフォローする(lib/letter_manager/follow_import.rb)
def process_follow_csv
  puts ''
  print_header 'CSVファイルからフォロー'
  print_info 'Mastodonの「フォロー」の書き出し(following_accounts.csv)を読み、このサーバのアカウントでフォローします'
  print_info 'コンテナの中からは、/app の下(ホストの作業ツリー)に置いたファイルを読めます'

  input = safe_gets('CSVファイルパス: ')
  if input.nil? || input.strip.empty?
    print_info 'フォロー処理をキャンセルしました'
    return
  end

  csv_path = File.expand_path(input.strip)
  unless File.file?(csv_path)
    print_error "CSVファイルが見つかりません: #{csv_path}"
    return
  end

  print_info "CSVファイルを読み込み中: #{csv_path}"
  preview = run_operation('follow_import_preview', 'path' => csv_path)
  return unless follow_import_ok?(preview)

  following = preview['following']
  new_follows = preview['new']
  puts ''
  print_info "フォローするアカウント: @#{preview['username']}"
  print_info "フォロー済み: #{following.length}件(CSVのフォローの設定だけを反映します)"
  print_info "新規フォロー対象: #{new_follows.length}件"
  print_info "読み飛ばした行: #{preview['skipped']}件(自分自身、またはアドレスの形でないもの)" if preview['skipped'].positive?

  if following.empty? && new_follows.empty?
    print_warning 'フォロー対象のアカウントが見つかりません'
    return
  end

  unless new_follows.empty?
    puts ''
    puts '新規フォロー対象のアカウント:'
    new_follows.each_with_index { |acct, index| puts "  #{index + 1}. #{acct}" }
  end
  puts ''

  answer = safe_gets("#{following.length + new_follows.length}件のアカウントを処理しますか? (y/N): ")
  return unless answer&.downcase == 'y'

  print_info 'フォロー処理を開始します...'
  result = run_operation('follow_import', 'path' => csv_path)
  return unless follow_import_ok?(result)

  puts ''
  print_success "フォロー処理完了: フォロー #{result['followed']}件, 設定の反映 #{result['updated']}件, 失敗 #{result['failed']}件"
end

def follow_import_ok?(result)
  case result['status']
  when 'ok'
    return true
  when 'no_account'
    print_error 'このサーバのアカウントがありません。先に a) でアカウントを作成してください'
  when 'error'
    print_error "CSVファイルを読めませんでした: #{result['message']}"
  else
    operation_failed(result)
  end
  false
end

def safe_gets(prompt = '')
  print prompt unless prompt.empty?
  input = gets
  return nil if input.nil?

  input.chomp.gsub(/[\x00-\x08\x0B-\x0C\x0E-\x1F\x7F]/, '')
end

def countdown_return(seconds, message = 'メニューに戻ります')
  print_info "#{message}... "
  seconds.downto(1) do |i|
    print "#{i} "
    $stdout.flush
    sleep 1
  end
  puts ''
end

# メニューの操作を1つ行う。途中で例外が起きても、ツールを終わらせずにメニューへ戻る
def run_menu_action(action)
  send(action)
rescue StandardError => e
  puts ''
  print_error "エラーが発生しました: #{e.class}: #{e.message}"
end

def main_loop
  FileUtils.chdir APP_ROOT do
    loop do
      system('clear') || system('cls')
      show_logo
      show_menu

      choice = safe_gets('選択してください (a-i, x): ')

      # 入力が中断された場合の処理
      if choice.nil?
        puts ''
        print_info '入力が中断されました。終了します。'
        break
      end

      if choice == 'x'
        puts ''
        print_success 'letter統合管理ツールを終了します'
        break
      end

      action = MENU_ACTIONS[choice]
      unless action
        puts ''
        print_error '無効な選択です。a-i, xを入力してください。'
        puts ''
        countdown_return(2)
        next
      end

      run_menu_action(action)

      puts ''
      puts ''
      # Enterキーでメニューに戻る
      safe_gets('Enterキーを押してメニューに戻ります...')
    end
  end
end

# スクリプト実行
main_loop if __FILE__ == $PROGRAM_NAME
