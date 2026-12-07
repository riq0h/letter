# frozen_string_literal: true

# R2のチェックサムの扱いは config/storage.yml(request_checksum_calculation・response_checksum_validation)で決める

# 添付の解析(画像の幅・高さなどをActive Storageが調べる処理)を行わない。寸法やblurhashは、
# 取り込む処理が自分で求めて列に入れる(MediaAttachmentCreationServiceなど)。
# variant_processor は縮小版(variant)を作るときの処理系で、いまは縮小版を作っていない
Rails.application.config.active_storage.variant_processor = :vips
Rails.application.config.active_storage.analyzers = []

# purge は、ストレージのオブジェクトを消せたときだけ行を消す(lib/storage_first_purge.rb)
Rails.application.config.to_prepare do
  ActiveStorage::Blob.prepend(StorageFirstPurge::Blob)
end
