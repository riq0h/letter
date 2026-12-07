# frozen_string_literal: true

# Active Storageの purge で、ストレージ(R2)のオブジェクトを先に消し、消せたときだけblobの行を消す。
# 行を先に消すと、ストレージの削除に失敗したときに、どの行も指さないオブジェクトがストレージに残る。
# ストレージの削除に失敗すると例外を投げ、blobの行は残る。添付の行は、purge を呼ぶ側(Active Storage)が
# 先に消しているので、残るのは添付の無いblobで、CacheCleanupJob の添付の無いblobの掃除がもう一度消す
# (すでに無いオブジェクトの削除は成功になる)
module StorageFirstPurge
  # ActiveStorage::Blob#purge(添付の purge と ActiveStorage::PurgeJob もこれを呼ぶ)
  module Blob
    def purge
      return unless persisted?
      # 添付が使っているblobは消さない
      return if attachments.exists?

      # 縮小版を先に、本体を後に消す。途中で失敗しても、行が残っている間は本体も残る
      service.delete_prefixed("variants/#{key}/") if image?
      service.delete(key)
      destroy
    rescue ActiveRecord::InvalidForeignKey
      Rails.logger.error "Blob #{id} (#{key}) was removed from the storage but is attached again; its record was kept"
      nil
    end
  end
end
