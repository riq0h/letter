# frozen_string_literal: true

# タイムラインの1件(投稿かブースト)をMastodonのStatusの形にする
module TimelineItemSerializer
  extend ActiveSupport::Concern

  included do
    include StatusSerializationHelper
  end

  # ブーストそのものが持たない項目。本文・添付・件数などは、reblog に入れた元の投稿が持つ
  # (Mastodonのブーストは、本文の無いStatusの行で、reblog に元の投稿を入れて返す)
  REBLOG_WRAPPER_BLANKS = {
    content: '',
    spoiler_text: '',
    sensitive: false,
    language: nil,
    edited_at: nil,
    url: nil,
    in_reply_to_id: nil,
    in_reply_to_account_id: nil,
    media_attachments: [],
    mentions: [],
    tags: [],
    emojis: [],
    card: nil,
    poll: nil,
    quote: nil,
    application: nil,
    pinned: false,
    replies_count: 0,
    reblogs_count: 0,
    favourites_count: 0,
    quotes_count: 0
  }.freeze

  private

  def serialize_timeline_item(item)
    item.is_a?(Reblog) ? serialized_reblog(item) : serialized_status(item)
  end

  # ブーストを、元の投稿を reblog に入れたStatusにする。ホーム・プロフィールの投稿一覧・ストリーミング・
  # ブーストの操作への応答で同じ形を返す。お気に入り・ブースト・ブックマークの状態は元の投稿のものを写す
  def serialized_reblog(reblog)
    original = serialized_status(reblog.object).merge(reblog: nil)

    original.merge(REBLOG_WRAPPER_BLANKS).merge(
      id: reblog.timeline_id,
      created_at: reblog.created_at.iso8601,
      uri: reblog.ap_id.presence || original[:uri],
      visibility: reblog_visibility(reblog),
      account: serialized_account(reblog.actor),
      reblog: original
    )
  end

  # 公開・未収載の投稿のブーストは、ブーストに記録した公開範囲。フォロワー限定の投稿(ブーストできるのは
  # 本人だけ)のブーストは、元の投稿の公開範囲(MastodonのReblogServiceと同じ)
  def reblog_visibility(reblog)
    return reblog.object.visibility unless reblog.object.publicly_accessible?

    reblog.visibility.presence || 'public'
  end
end
