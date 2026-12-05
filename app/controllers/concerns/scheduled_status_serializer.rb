# frozen_string_literal: true

# 予約投稿をMastodonのAPIの形にする。添付は、投稿と同じくMediaSerializerで整える
module ScheduledStatusSerializer
  extend ActiveSupport::Concern
  include MediaSerializer

  private

  def serialized_scheduled_status(scheduled_status)
    scheduled_status.to_mastodon_api.merge(media_attachments: serialized_scheduled_media(scheduled_status))
  end

  # 指定された media_attachment_ids の順に並べる
  def serialized_scheduled_media(scheduled_status)
    ids = Array(scheduled_status.media_attachment_ids).map(&:to_s)
    return [] if ids.empty?

    media = MediaAttachment.where(id: ids, actor: scheduled_status.actor).index_by { |attachment| attachment.id.to_s }
    ids.filter_map { |id| serialize_single_media_attachment(media[id]) }
  end
end
