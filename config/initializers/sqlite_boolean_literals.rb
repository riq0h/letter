# frozen_string_literal: true

# SQLite に書く真偽値を 1・0 にする。部分インデックスの条件(WHERE local = 1、is_pinned_only = 0)と
# 同じ形にするため。SQLite のプランナは TRUE と 1 を同じ条件とみなさないので、TRUE と書くと
# 部分インデックスを使えず、INDEXED BY で指定した問い合わせは「no query solution」で失敗する。
# 値が SQL の文字として書かれるのは、query_log_tags を有効にしていてプリペアドステートメントを
# 使わないため(config/initializers/active_record.rb)。? で渡すと、どちらの書き方でも部分インデックスは使えない
module SqliteBooleanLiterals
  def quoted_true
    '1'
  end

  def quoted_false
    '0'
  end
end

ActiveSupport.on_load(:active_record_sqlite3adapter) do
  prepend SqliteBooleanLiterals
end
