# frozen_string_literal: true

# IDによるページング(Mastodonの Paginable#to_a_paginated_by_id と同じ意味)。
# - max_id: そのIDより古いもの
# - since_id: そのIDより新しいもののうち、最新のlimit件(間は飛ばす)
# - min_id: そのIDより新しいもののうち、そのIDに近い(古い)方からlimit件(間を飛ばさない)。since_id より優先する
# どの場合も、新しい順の配列を返す
module IdPagination
  # ブーストを時刻で大まかに絞るときの余裕(秒。2ミリ秒ぶん)と、そのぶん余分に読む件数。
  # timeline_id の時刻はミリ秒に丸めてあるので、境のIDとの厳密な比較は読んだ後にする
  REBLOG_TIME_SLACK = 0.002
  REBLOG_EXTRA_ROWS = 5

  module_function

  # 新しい順の配列で返す。cursor は max_id・since_id・min_id。column を省くと relation の主キーで比べる
  def page(relation, limit, column: nil, **cursor)
    max_id, since_id, min_id = cursor.assert_valid_keys(:max_id, :since_id, :min_id).values_at(:max_id, :since_id, :min_id)
    column ||= relation.klass.arel_table[relation.klass.primary_key]
    lower = min_id.presence || since_id.presence

    relation = relation.where(column.lt(max_id)) if max_id.present?
    relation = relation.where(column.gt(lower)) if lower
    rows = relation.reorder(min_id.present? ? column.asc : column.desc).limit(limit).to_a
    min_id.present? ? rows.reverse : rows
  end

  # ブーストを timeline_id(作成時刻から作るID。投稿のIDと同じ並びに入る)でページングする。
  # 新しい順の配列で返す
  def reblog_page(relation, limit, max_id: nil, since_id: nil, min_id: nil)
    lower = min_id.presence || since_id.presence
    ascending = min_id.present?

    relation = relation.where(reblogs: { created_at: ...(id_time(max_id) + REBLOG_TIME_SLACK) }) if max_id.present?
    relation = relation.where(reblogs: { created_at: (id_time(lower) - REBLOG_TIME_SLACK).. }) if lower
    direction = ascending ? :asc : :desc
    rows = relation.reorder(created_at: direction, id: direction).limit(limit + REBLOG_EXTRA_ROWS).to_a

    rows = rows.select { |reblog| reblog.timeline_id.to_i < max_id.to_i } if max_id.present?
    rows = rows.select { |reblog| reblog.timeline_id.to_i > lower.to_i } if lower
    rows = rows.sort_by { |reblog| reblog.timeline_id.to_i }
    ascending ? rows.first(limit).reverse : rows.last(limit).reverse
  end

  # IDが表す時刻。数字でないIDや大きすぎるIDでも例外にしない
  def id_time(id)
    Letter::Snowflake.extract_timestamp(id.to_i.clamp(0, (1 << 63) - 1))
  end
end
