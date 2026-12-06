# frozen_string_literal: true

# 保持期間を過ぎた他サーバの投稿のうち、こちらの操作と関係の無いものを消す。
# 消す対象の決め方は、Mastodonの `tootctl statuses remove`(既定のオプション)と同じ:
# リレーから届いた投稿や、フォローしていない相手の投稿で、こちらから反応していないものだけを消す。
# 次の投稿は残す。
# - このサーバの投稿、フォローしている相手の投稿、DM、ピン留めの表示のために取り込んだ投稿、投票(Vote)
# - こちらのアカウントがお気に入り・ブックマーク・ブースト・投票した投稿、フィルタに入れた投稿
# - こちらのアカウントへのメンションを含む投稿、通知が指している投稿
# - こちらのアカウントが投稿した会話の投稿、こちらの投稿への返信と、こちらの投稿の返信先
# - こちらの投稿と引用でつながる投稿
# - 予約投稿が返信先・引用元として指している投稿
# - ピン留めされている投稿、保持期間内にブーストされた投稿
# - 返信や引用が残っている投稿(返信・引用の側が先に消えてから消す。残した投稿の返信先と引用元は残る)
class RemoteStatusPurger
  # 1回に調べる件数と、消す件数の上限
  SCAN_LIMIT = 20_000
  PURGE_LIMIT = 2_000
  # 残すかどうかをまとめて問い合わせる単位
  BATCH_SIZE = 200
  # 調べ終えた位置(投稿のID)。次の回はその続きから調べ、最後まで調べたら先頭に戻る
  CURSOR_KEY = 'remote_status_purger:cursor'
  CURSOR_TTL = 7.days

  SCANNED_COLUMNS = %i[id ap_id actor_id local object_type visibility is_pinned_only conversation_id
                       conversation_ap_id in_reply_to_ap_id created_at].freeze
  Candidate = Struct.new(*SCANNED_COLUMNS)
  # 予約投稿の params のうち、ほかの投稿のIDを持つキー
  SCHEDULED_REFERENCE_KEYS = %w[in_reply_to_id quoted_status_id].freeze

  def initialize(cutoff)
    @cutoff = cutoff
    # 保存した時刻が cutoff より前の投稿のIDは、必ずこのIDより小さい(IDの時刻は保存した時刻か、それより前)
    @max_id = Letter::Snowflake.generate_at(cutoff, sequence: 0)
    @scanned = 0
    @purged = 0
  end

  # 消した件数を返す
  def purge
    cursor = Rails.cache.read(CURSOR_KEY)

    while @scanned < SCAN_LIMIT && @purged < PURGE_LIMIT
      batch = next_batch(cursor)
      cursor = batch.last&.id
      break if batch.empty?

      @scanned += batch.size
      purge_batch(batch)
    end

    cursor ? Rails.cache.write(CURSOR_KEY, cursor, expires_in: CURSOR_TTL) : Rails.cache.delete(CURSOR_KEY)
    @purged
  end

  private

  # 主キーの順に読む。残すかどうかは列を読んでから決めるので、問い合わせの条件はIDの範囲だけにする。
  # 読む件数は消せる残りの件数までにして、1回に消す件数が上限を超えないようにする
  def next_batch(cursor)
    scope = ActivityPubObject.where(id: ...@max_id).order(:id).limit([BATCH_SIZE, PURGE_LIMIT - @purged].min)
    scope = scope.where('objects.id > ?', cursor) if cursor
    scope.pluck(*SCANNED_COLUMNS).map { |row| Candidate.new(*row) }
  end

  def purge_batch(batch)
    candidates = batch.select { |candidate| expendable?(candidate) }
    return if candidates.empty?

    kept_ids = kept_ids_among(candidates)
    candidates.each do |candidate|
      next if kept_ids.include?(candidate.id)

      purge_status(candidate.id)
    end
  end

  # 投稿そのものの列だけで分かる条件
  def expendable?(candidate)
    return false if candidate.local || kept_actor_ids.include?(candidate.actor_id)
    return false if candidate.created_at >= @cutoff
    return false if candidate.object_type == 'Vote' || candidate.visibility == 'direct'
    return false if candidate.is_pinned_only || candidate.conversation_id.present?
    return false if local_conversation_keys.include?(candidate.conversation_ap_id)

    return false if scheduled_reference_ids.include?(candidate.id.to_s)

    local_reply_targets.exclude?(candidate.ap_id)
  end

  # ほかの表から参照されていて残す投稿のID
  def kept_ids_among(candidates)
    ids = candidates.map(&:id)
    kept = Set.new(interacted_ids(ids))
    kept.merge(referenced_ids(ids))
    kept.merge(quote_linked_ids(ids))

    replied = replied_ap_ids(candidates.map(&:ap_id))
    local_parents = local_parent_ap_ids(candidates)
    kept.merge(candidates.select { |c| replied.include?(c.ap_id) || local_parents.include?(c.in_reply_to_ap_id) }.map(&:id))
  end

  # こちらのアカウントが反応した投稿
  def interacted_ids(ids)
    Bookmark.where(object_id: ids).pluck(:object_id) +
      Favourite.where(object_id: ids, actor_id: local_actor_ids).pluck(:object_id) +
      Reblog.where(object_id: ids).where('reblogs.actor_id IN (?) OR reblogs.created_at >= ?', local_actor_ids, @cutoff).pluck(:object_id) +
      Poll.where(object_id: ids).joins(:poll_votes).where(poll_votes: { actor_id: local_actor_ids }).pluck(:object_id) +
      FilterStatus.where(status_id: ids).pluck(:status_id)
  end

  # ピン留め・こちらのアカウントへのメンション・通知から指されている投稿
  def referenced_ids(ids)
    PinnedStatus.where(object_id: ids).pluck(:object_id) +
      Mention.where(object_id: ids, actor_id: local_actor_ids).pluck(:object_id) +
      Notification.where(activity_type: 'ActivityPubObject', activity_id: ids).pluck(:activity_id)
  end

  # 引用されている投稿(引用している投稿が残っている間)と、こちらの投稿を引用している投稿
  def quote_linked_ids(ids)
    QuotePost.where(quoted_object_id: ids).pluck(:quoted_object_id) +
      QuotePost.where(object_id: ids).joins(:quoted_object).where(objects: { local: true }).pluck(:object_id)
  end

  # 返信が残っている投稿のURI
  def replied_ap_ids(ap_ids)
    ActivityPubObject.where(in_reply_to_ap_id: ap_ids).distinct.pluck(:in_reply_to_ap_id)
  end

  # 返信先のうち、このサーバの投稿のURI
  def local_parent_ap_ids(candidates)
    parents = candidates.filter_map(&:in_reply_to_ap_id).uniq
    return [] if parents.empty?

    ActivityPubObject.where(ap_id: parents, local: true).pluck(:ap_id)
  end

  def purge_status(id)
    status = ActivityPubObject.find_by(id: id, local: false)
    return unless status

    status.expiring_cached_copy = true
    ActivityPubObject.transaction do
      # まとめて調べてから消すまでの間に、こちらのアカウントが反応した投稿は残す
      next if interacted_since_check?(status)

      # 他サーバのアカウントのお気に入り・ブーストは、取り消しとして扱わずに消す
      Favourite.where(object_id: id).where.not(actor_id: local_actor_ids).delete_all
      Reblog.where(object_id: id).where.not(actor_id: local_actor_ids).delete_all
      status.destroy!
      @purged += 1
    end
  rescue StandardError => e
    Rails.logger.warn "RemoteStatusPurger: failed to purge #{id}: #{e.message}"
  end

  def interacted_since_check?(status)
    Favourite.exists?(object_id: status.id, actor_id: local_actor_ids) ||
      Bookmark.exists?(object_id: status.id) ||
      Reblog.exists?(object_id: status.id, actor_id: local_actor_ids) ||
      ActivityPubObject.exists?(in_reply_to_ap_id: status.ap_id, local: true) ||
      scheduled_reference?(status.id)
  end

  # 予約投稿が返信先(in_reply_to_id)・引用元(quoted_status_id)として指している投稿のID(文字列)。
  # 公開のときに、このIDで投稿を探す
  def scheduled_reference_ids
    @scheduled_reference_ids ||= ScheduledStatus.pluck(:params).each_with_object(Set.new) do |params, ids|
      next unless params.is_a?(Hash)

      SCHEDULED_REFERENCE_KEYS.each { |key| ids << params[key].to_s if params[key].present? }
    end
  end

  def scheduled_reference?(id)
    conditions = SCHEDULED_REFERENCE_KEYS.map { |key| "CAST(json_extract(params, '$.#{key}') AS TEXT) = :id" }
    ScheduledStatus.exists?([conditions.join(' OR '), { id: id.to_s }])
  end

  def local_actor_ids
    @local_actor_ids ||= Actor.where(local: true).pluck(:id)
  end

  # このサーバのアカウントと、フォローしている相手(承認待ちを含む)
  def kept_actor_ids
    @kept_actor_ids ||= Set.new(local_actor_ids).merge(Follow.where(actor_id: local_actor_ids).pluck(:target_actor_id))
  end

  # こちらのアカウントが投稿した会話
  def local_conversation_keys
    load_local_references
    @local_conversation_keys
  end

  # こちらの投稿の返信先のURI
  def local_reply_targets
    load_local_references
    @local_reply_targets
  end

  def load_local_references
    return if @local_conversation_keys

    rows = ActivityPubObject.where(local: true).pluck(:conversation_ap_id, :in_reply_to_ap_id)
    @local_conversation_keys = rows.filter_map(&:first).to_set
    @local_reply_targets = rows.filter_map(&:last).to_set
  end
end
