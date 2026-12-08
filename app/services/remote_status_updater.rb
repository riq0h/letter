# frozen_string_literal: true

# 他サーバの投稿の更新(Update)を、手元の投稿に反映する
# (MastodonのActivityPub::ProcessStatusUpdateServiceに当たる)。
# - 文書の updated が手元の編集時刻より新しければ、編集として本文・注意書き・添付・ハッシュタグを反映する
# - 手元の編集時刻より古ければ、遅れて届いた古い更新なので何もしない
# - どちらでもなければ(updated が無い、または同じ)、編集ではない更新(投票の票数など)なので本文には触れない
class RemoteStatusUpdater
  include ActivityPubMediaHandler

  def initialize(object, object_data)
    @object = object
    @data = object_data
    @edited_at = parse_time(object_data['updated'])
  end

  # 手元の内容のほうが新しいか(Mastodonの already_updated_more_recently? と、古い更新を断る分岐)
  def stale?
    @object.edited_at.present? && (@edited_at.nil? || @edited_at < @object.edited_at)
  end

  # 編集として反映する更新か
  def edit?
    @edited_at.present? && (@object.edited_at.nil? || @edited_at > @object.edited_at)
  end

  # 編集を反映する。編集前の記録・添付・本文・ハッシュタグを1つのトランザクションで確定する。
  # 本文・注意書き・添付のどれかが変わったとき(Mastodonの significant_changes?)だけ、編集時刻を進めて
  # 編集前の内容を履歴に残し、trueを返す。保存できない内容や、先に反映済みの編集なら、何も変えずnilを返す
  def apply_edit!
    plan = plan_media_attachments
    @object.poll
    created = []
    significant = false

    @object.transaction do
      # 書き込みから始める(読んでから書くと、ほかの書き込みと重なったときに待たずに失敗する)
      snapshot = StatusEdit.create_snapshot(@object, at: @edited_at)
      # 同じ編集が共有inboxと個人のinboxに同時に届いたときは、先に反映されたほうだけを残す
      raise ActiveRecord::Rollback if applied_meanwhile?

      created = save_media_plan(plan)
      significant = assign_content(media_changed: plan[:changed] || created.any?)
      @object.save!
      sync_hashtags
      snapshot.destroy! unless significant
    end

    if @applied_meanwhile
      @object.reload
      return nil
    end

    @object.media_attachments.reset
    created.each { |media| RemoteMediaDownloadJob.perform_later(media.id) if media.supported_format? }
    if significant
      notify_rebloggers
      notify_quoters
    end
    significant
  rescue ActiveRecord::RecordInvalid => e
    # 保存できない編集は記録して受け取りを終える(500を返すと、相手が同じ編集を送り直し続ける)
    Rails.logger.warn "⚠️ Could not apply Update to #{@object.ap_id}: #{e.message}"
    @object.reload
    nil
  end

  private

  def applied_meanwhile?
    known = ActivityPubObject.where(id: @object.id).pick(:edited_at)
    @applied_meanwhile = known.present? && known >= @edited_at
  end

  def parse_time(value)
    Time.zone.parse(value) if value.is_a?(String)
  rescue ArgumentError
    nil
  end

  # 文書の添付を、取得元のURLで手元の添付と突き合わせる(Mastodonの update_media_attachments! と同じ)。
  # 取り込む添付と数の上限は、新しく受け取った投稿と同じ(同じURLの添付は1つにまとめる)。
  # 残る添付は取り込んだファイルごとそのまま使い、新しい添付だけを作る。文書から消えた添付は、
  # 投稿に付けたまま載せる順番から外す(編集前の版が履歴で参照するため)
  def plan_media_attachments
    previous = @object.media_attachments.to_a
    entries = remote_media_entries(@data, unique: true).map do |attachment, url|
      { data: attachment, media: previous.find { |media| media.remote_url == url } }
    end
    kept_ids = entries.filter_map { |entry| entry[:media]&.id }

    previous_ids = @object.ordered_media_attachments.map(&:id)

    { entries: entries, previous_ids: previous_ids,
      changed: kept_ids != previous_ids ||
        entries.any? { |entry| entry[:media] && entry[:media].description != remote_media_description(entry[:data]) } }
  end

  # 残る添付の説明・注目点などを更新し、新しい添付を作る。載せる順番を文書の順にして、新しく作った添付を返す。
  # 注目点だけの変更は、編集として数えない(Mastodonの MediaAttachmentParser#significantly_changes? と同じ)。
  # 使える形のblurhashが届かなければ、今のblurhashを残す
  def save_media_plan(plan)
    created = []
    current = plan[:entries].filter_map do |entry|
      media = entry[:media]
      if media
        media.update!(description: remote_media_description(entry[:data]),
                      blurhash: remote_media_blurhash(entry[:data]) || media.blurhash,
                      focus: entry[:data]['focalPoint'])
      else
        media = save_media_attachment(@object, entry[:data])
        created << media if media
      end
      media
    end

    current_ids = current.map(&:id)
    @object.ordered_media_attachment_ids = current_ids if current_ids != plan[:previous_ids]
    created
  end

  # 本文は、新しく受け取った投稿と同じく、届いたまま保存する(書き換えない)。
  # 手元の本文も届いたままなので、文書の本文が同じなら変更として数えない
  def assign_content(media_changed:)
    @object.content = updated_content
    @object.assign_attributes(
      content_plaintext: ActivityPub::HtmlStripper.strip(@object.content),
      summary: RemoteObjectConversion.summary(@data),
      sensitive: @data['sensitive'] || false,
      # 編集後の文書に書かれた言語にする。書かれていなければ nil(Mastodonと同じ)
      language: ActivityPubLanguage.of(@data),
      raw_data: @data.to_json
    )
    significant = @object.content_changed? || @object.summary_changed? || media_changed
    @object.edited_at = @edited_at if significant
    significant
  end

  # 記事や動画などの種類は、受け取ったときと同じく題名とリンクの本文にする(RemoteObjectConversion)
  def updated_content
    return RemoteObjectConversion.content(@data) if RemoteObjectConversion.converted?(@data['type'])

    @data['content'].is_a?(String) ? @data['content'] : ''
  end

  # ハッシュタグを編集後の tag に合わせる(Mastodonの update_tags! と同じ)。名前と数の上限は、新しく受け取った
  # 投稿と同じ(RemoteHashtagRecorder)
  def sync_hashtags
    tags = RemoteHashtagRecorder.hashtag_names(@data).filter_map { |name| Tag.find_or_create_by_display_name(name) }.uniq

    @object.object_tags.where.not(tag_id: tags.map(&:id)).destroy_all
    tags.each { |tag| ObjectTag.find_or_create_by!(object: @object, tag: tag) }
  end

  # この投稿をブーストしたこちらのユーザに、編集されたことを通知する
  # (MastodonのFanOutOnWriteService#notify_about_update と同じ)
  def notify_rebloggers
    Actor.local.where(id: Reblog.where(object_id: @object.id).select(:actor_id)).find_each do |actor|
      Notification.create_update_notification(@object, actor)
    end
  rescue StandardError => e
    Rails.logger.error "Failed to notify about the edit of #{@object.ap_id}: #{e.message}"
  end

  # この投稿を引用したこちらのユーザに、引用した投稿が編集されたことを通知する(Mastodonの
  # FanOutOnWriteService#notify_about_update の quoted_update と同じ)。引用として出している引用だけで、
  # 作者のサーバの承認を待っている引用には通知しない
  def notify_quoters
    QuotePost.where(quoted_object_id: @object.id, actor_id: Actor.local.select(:id)).includes(:actor).find_each do |quote_post|
      Notification.create_quoted_update_notification(quote_post) unless quote_post.awaiting_approval?
    end
  rescue StandardError => e
    Rails.logger.error "Failed to notify the quoters about the edit of #{@object.ap_id}: #{e.message}"
  end
end
