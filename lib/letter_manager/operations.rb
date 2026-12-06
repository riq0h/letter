# frozen_string_literal: true

require_relative 'accounts'
require_relative 'follow_import'
require_relative 'status_report'

module LetterManager
  # 管理ツール(bin/letter_manager.rb)が Rails の中で行う操作。名前で選び、入力された値はハッシュで受け取り、
  # 結果は JSON にできるハッシュで返す。入力をコードの文字列に埋め込まずに済むよう、行える操作はここに決めておく
  module Operations
    OPERATIONS = {
      'local_accounts' => ->(_params, _progress) { Accounts.list },
      'account_exists' => ->(params, _progress) { Accounts.exists(params['username']) },
      'create_account' => lambda { |params, _progress|
        Accounts.create(username: params['username'], password: params['password'],
                        display_name: params['display_name'].to_s, note: params['note'].to_s)
      },
      'change_password' => ->(params, _progress) { Accounts.change_password(username: params['username'], password: params['password']) },
      'revoke_access' => ->(params, _progress) { Accounts.revoke_access(params['username']) },
      'deletion_target' => ->(params, _progress) { Accounts.deletion_target(params['identifier']) },
      'delete_account' => ->(params, _progress) { Accounts.delete(params['id']) },
      'oauth_token' => ->(params, _progress) { Accounts.oauth_token(params['username']) },
      'status' => ->(_params, _progress) { StatusReport.call },
      'follow_import_preview' => ->(params, _progress) { FollowImport.new(params['path']).preview },
      'follow_import' => ->(params, progress) { FollowImport.new(params['path']).run(progress) }
    }.freeze

    module_function

    # progress には、途中経過の1行を受け取るものを渡す(CSVからのフォローが1件ごとに呼ぶ)
    def call(name, params = {}, progress: ->(_text) {})
      operation = OPERATIONS.fetch(name) { raise ArgumentError, "unknown operation: #{name}" }
      operation.call(params || {}, progress)
    end
  end
end
