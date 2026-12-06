# frozen_string_literal: true

class Marker < ApplicationRecord
  TIMELINES = %w[home notifications].freeze

  # 送られた位置が今の位置より先(数値として大きいID)のときだけ書き、版と更新日時はいつも進める。
  # IDは文字列で持っているので、辞書順('9' > '358020')にならないよう数値にして比べる
  ADVANCE_SQL = <<~SQL.squish.freeze
    last_read_id = CASE WHEN CAST(excluded.last_read_id AS INTEGER) > CAST(markers.last_read_id AS INTEGER)
                        THEN excluded.last_read_id ELSE markers.last_read_id END,
    version = markers.version + 1,
    updated_at = excluded.updated_at
  SQL

  belongs_to :actor

  validates :timeline, presence: true, inclusion: { in: TIMELINES }
  validates :last_read_id, presence: true
  validates :actor_id, uniqueness: { scope: :timeline }

  scope :for_timeline, ->(timeline) { where(timeline: timeline) }
  scope :recent, -> { order(updated_at: :desc) }

  # 既読位置を last_read_id まで進め、進めた後のマーカーを返す(直後に通知の削除でマーカーが消えていれば nil)。
  # 今より前の位置は書かない(後退させない)。比べるのと書くのを1つの文で行うので、2つのクライアントが同時に
  # 送っても、後から書いた低い位置で巻き戻らない。初めてのマーカーを同時に作ろうとしても、
  # 一意索引(actor_id, timeline)の上で1行にまとまる
  def self.advance!(actor, timeline, last_read_id)
    raise ArgumentError, "unknown timeline: #{timeline}" unless TIMELINES.include?(timeline)

    now = Time.current
    upsert({ actor_id: actor.id, timeline: timeline, last_read_id: last_read_id.to_s, version: 1,
             created_at: now, updated_at: now },
           unique_by: %i[actor_id timeline], on_duplicate: Arel.sql(ADVANCE_SQL))
    find_by(actor_id: actor.id, timeline: timeline)
  end
end
