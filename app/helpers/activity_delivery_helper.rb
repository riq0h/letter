# frozen_string_literal: true

# SendActivityJobのトランザクション安全な登録ヘルパー
#
# ActiveRecordトランザクション内でSendActivityJob.perform_laterを呼ぶと、
# Activityレコードがコミットされる前にジョブが実行され、
# RecordNotFoundで破棄される競合状態が発生する。
#
# このヘルパーはジョブ登録を、開いているトランザクションがすべてコミットされた後まで遅延させる
# (トランザクションの外なら、その場で登録する)。巻き戻されたときは登録しない
module ActivityDeliveryHelper
  def enqueue_send_activity(activity, inbox_urls)
    return if inbox_urls.blank?

    activity_id = activity.id
    ActiveRecord.after_all_transactions_commit do
      SendActivityJob.perform_later(activity_id, inbox_urls)
    end
  end
end
