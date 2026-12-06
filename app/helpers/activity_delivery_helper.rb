# frozen_string_literal: true

# 活動(Activity)を宛先のinboxへ届けるジョブ(SendActivityJob)を積む。宛先が無ければ積まない。
# トランザクションの中で呼ばれたときは、確定してから積む(ApplicationJob の enqueue_after_transaction_commit)
module ActivityDeliveryHelper
  def enqueue_send_activity(activity, inbox_urls)
    return if inbox_urls.blank?

    SendActivityJob.perform_later(activity.id, inbox_urls)
  end
end
