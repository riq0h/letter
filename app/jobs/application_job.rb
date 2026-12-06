# frozen_string_literal: true

class ApplicationJob < ActiveJob::Base
  # 一過性のSQLiteロック競合を各ジョブ内でその場リトライできるようにする
  include DatabaseLockRetryable

  # トランザクションの中で積まれたジョブは、確定してから積み、巻き戻したときは積まない。
  # ジョブの表は別のデータベース(queue)にあって、積んだ時点で確定する。確定前のトランザクションの中で
  # 積むと、ワーカーが先に取り出し、まだ見えない記録を読めずにジョブを捨てる(ActiveJob::DeserializationError)
  self.enqueue_after_transaction_commit = true

  # データベースのロックが空かずに失敗したジョブは、間を置いてやり直す。SQLiteのアダプタは、ロックの競合
  # (database is locked)を ActiveRecord::StatementTimeout にする(ActiveRecord::Deadlocked は起きない)
  retry_on ActiveRecord::StatementTimeout, wait: :polynomially_longer, attempts: 5

  # 基盤となるレコードが利用できない場合、ほとんどのジョブは無視しても安全
  discard_on ActiveJob::DeserializationError

  private

  def handle_error(error, context_message = nil)
    message = context_message || "#{self.class.name} error"
    Rails.logger.error "💥 #{message}: #{error.message}"
    Rails.logger.error error.backtrace.first(3).join("\n")

    # 例外を投げ直し、再試行するかどうかは各ジョブの retry_on / discard_on に任せる
    raise error
  end
end
