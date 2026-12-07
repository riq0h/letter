# frozen_string_literal: true

# 期限切れのキャッシュとファイルをクリーンアップするジョブ
class CacheCleanupJob < ApplicationJob
  queue_as :low_priority

  # config/recurring.yml で1時間ごとに実行。段階ごとに1回あたりの削除件数に上限を設け
  # (R2削除は1件約0.5秒)、通常は1時間以内に終わる量にする。大量に溜まった場合も
  # 巨大な1回にならず、毎時の実行で1日程度かけて自動的に解消する
  MAX_MEDIA_PURGE_PER_RUN = 4_000
  # 1つの段階で、これだけ続けて削除に失敗したら、その回は打ち切る(R2に届かない間、残りの全件で待たないため)。
  # 1件でも消せれば数え直す。消せなかったものはblobの行が残り、後の回にもう一度消す
  MAX_PURGE_FAILURES_PER_STAGE = 20
  # どこにも添付されていないblobを、孤児とみなして消すまでの期間
  ORPHANED_BLOB_AGE = 7.days

  # どの投稿にも付いていない自分の添付を残す期間(MastodonのVacuum::MediaAttachmentsVacuumは1日)
  UNATTACHED_MEDIA_TTL = 2.days

  # 長引いた回と次の回が並行して同じ行を削除しないよう、同時実行は1つまで
  # (後続は先行の完了まで待機。durationは1回の最長所要時間より長く)
  limits_concurrency to: 1, key: 'cache_cleanup', duration: 2.hours

  # 段階ごとに例外を受け止め、前の段階で失敗しても後の段階は実行する
  def perform
    %i[cleanup_cached_remote_media cleanup_unattached_local_media cleanup_orphaned_blobs].each do |stage|
      send(stage)
    rescue StandardError => e
      Rails.logger.error "CacheCleanupJob #{stage} failed: #{e.message}"
      Rails.logger.error e.backtrace.first(5).join("\n")
    end
  end

  private

  # キャッシュされたリモートメディアの期限切れファイルを削除する。元のURLから取り直せるものだけが対象。
  # このサーバのアカウントがやり取りした投稿(お気に入り・ブックマーク・返信・ブースト・引用)のメディアは、
  # 元のサーバが無くなったり、元のファイルが取れなくなったりした後も見られるよう、期限を過ぎても残す(Mastodonの `tootctl media remove
  # --keep-interacted` と同じ範囲)。やり取りを取り消せば、次の回から消す対象に戻る。
  # 動画のサムネイルは残す(小さく、消すとプレビューが動画そのもののURLになって表示されなくなるため)。
  # R2のオブジェクトを消せなかったものは、添付を外して取り直せる状態にし、blobの行だけを残す
  # (StorageFirstPurge)。残ったblobは、添付の無いblobの掃除が消し直す
  def cleanup_cached_remote_media
    # 保持期間はInstanceConfig(media_cache_retention_days、既定14日)
    stale = MediaAttachment.where(processing_status: 'cached')
                           .where.not(remote_url: [nil, ''])
                           .where(updated_at: ...InstanceConfig.media_cache_retention_period.ago)
                           .without_local_interaction
                           .limit(MAX_MEDIA_PURGE_PER_RUN)

    expired_count = 0
    failures = 0
    stale.find_each do |media|
      expire_cached_file(media)
      expired_count += 1
      failures = 0
    rescue StandardError => e
      Rails.logger.warn "Failed to purge cached media #{media.id}: #{e.message}"
      failures += 1
      break if failures >= MAX_PURGE_FAILURES_PER_STAGE
    end

    Rails.logger.info "CacheCleanupJob: purged #{expired_count} cached remote media files"
  end

  # 添付の行が消えていれば、R2のオブジェクトを消せなかったときも、取り直せる状態(pending)にする
  def expire_cached_file(media)
    media.file.purge if media.file.attached?
  ensure
    unless ActiveStorage::Attachment.exists?(record_type: 'MediaAttachment', record_id: media.id, name: 'file')
      media.update_column(:processing_status, 'pending')
    end
  end

  # アップロードしたまま投稿しなかった添付や、削除した投稿から外れた添付を、レコードとファイルごと消す
  # (MastodonのVacuum::MediaAttachmentsVacuum#vacuum_orphaned_records!と同じ)。
  # 予約投稿が使う添付と、編集履歴が引く添付は残す
  def cleanup_unattached_local_media
    stale = MediaAttachment.unattached
                           .where(actor_id: Actor.where(local: true).select(:id))
                           .where(updated_at: ...UNATTACHED_MEDIA_TTL.ago)
                           .where.not(id: unattached_media_ids_in_use)
                           .limit(MAX_MEDIA_PURGE_PER_RUN)

    removed_count = 0
    stale.find_each do |media|
      media.destroy
      removed_count += 1
    rescue StandardError => e
      Rails.logger.warn "Failed to remove unattached media #{media.id}: #{e.message}"
    end

    Rails.logger.info "CacheCleanupJob: removed #{removed_count} unattached local media"
  end

  def unattached_media_ids_in_use
    scheduled = ScheduledStatus.where.not(media_attachment_ids: nil).pluck(:media_attachment_ids)
    edited = StatusEdit.where.not(media_ids: nil).pluck(:media_ids)
    (scheduled + edited).flatten.filter_map { |media_id| Integer(media_id, exception: false) }.uniq
  end

  # どこにも添付されていない古いblobを、R2のオブジェクトごと消す。アップロードに失敗して残ったもの
  # (create_and_upload!はblobの行を作ってからアップロードする)と、R2の削除に失敗して行が残ったもの
  # (StorageFirstPurge)が対象。後者はここで消し直す。キーの接頭辞(img/・cache/・avatar/・header/・
  # emoji/・thumb/、接頭辞の無いもの)は問わない。添付があるものと、作ってから7日以内のものは残す。
  # 1回あたりの件数に上限を設け、溜まっていても毎時の実行で少しずつ消す
  def cleanup_orphaned_blobs
    orphaned_blobs = ActiveStorage::Blob
                     .where(created_at: ...ORPHANED_BLOB_AGE.ago)
                     .where.missing(:attachments)
                     .limit(MAX_MEDIA_PURGE_PER_RUN)

    count = 0
    failures = 0
    orphaned_blobs.find_each do |blob|
      blob.purge
      count += 1
      failures = 0
    rescue StandardError => e
      Rails.logger.warn "Failed to purge orphaned blob #{blob.id}: #{e.message}"
      failures += 1
      break if failures >= MAX_PURGE_FAILURES_PER_STAGE
    end

    Rails.logger.info "CacheCleanupJob: purged #{count} orphaned blobs"
  end
end
