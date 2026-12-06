# frozen_string_literal: true

# スレッドの文脈(GET /api/v1/statuses/:id/context)に出す祖先と子孫
# (MastodonのApi::V1::Statuses::ContextsControllerとStatus::ThreadingConcernと同じ形)。
# 返信の関係を1回の再帰クエリでたどって候補を集め、見る人に見せない投稿を除いてから、まとめて読み込む
class StatusContextQuery
  # ログインしているときの、祖先・子孫それぞれの件数の上限。返信の深さは制限しない
  # (MastodonのCONTEXT_LIMITは4,096。取りこぼし防止のためやや寛容に)
  CONTEXT_LIMIT = 8_192
  # ログインしていないときの上限(Mastodonは祖先40・子孫60・子孫の深さ20。同じくやや寛容に)
  ANCESTORS_LIMIT = 80
  DESCENDANTS_LIMIT = 120
  DESCENDANTS_DEPTH_LIMIT = 40

  PUBLIC_VISIBILITIES = %w[public unlisted].freeze

  STATUS_INCLUDES = {
    actor: { avatar_attachment: :blob, header_attachment: :blob },
    media_attachments: { file_attachment: :blob, thumbnail_attachment: :blob },
    poll: [], tags: [],
    mentions: { actor: { avatar_attachment: :blob, header_attachment: :blob } }
  }.freeze

  # 返信先を根の方へたどる。同じ投稿に戻ってきたら(返信の循環)、UNIONが同じ行を加えないので止まる。
  # 文脈を開いた投稿自身は祖先に入れない
  ANCESTORS_SQL = <<~SQL.squish
    WITH RECURSIVE chain(id, ap_id, in_reply_to_ap_id, actor_id, visibility) AS (
      SELECT id, ap_id, in_reply_to_ap_id, actor_id, visibility FROM objects
      WHERE ap_id = :parent AND id <> :id
      UNION
      SELECT objects.id, objects.ap_id, objects.in_reply_to_ap_id, objects.actor_id, objects.visibility
      FROM chain JOIN objects ON objects.ap_id = chain.in_reply_to_ap_id
      WHERE objects.id <> :id
      LIMIT :limit
    )
    SELECT id, ap_id, in_reply_to_ap_id, actor_id, visibility FROM chain
  SQL

  # 返信をたどる。深い方から先に取り出すので、各投稿の下の返信を集め終えてから次の投稿へ進み、
  # 同じ深さでは古い(idの小さい)方から取り出す(深さ優先)。件数の上限で打ち切るときは、
  # Mastodonと同じく、この順で先の方を残す。投稿の返信先は1つなので、文脈を開いた投稿に
  # 戻らない限り(返信の循環)同じ投稿を2回たどることはない
  DESCENDANTS_SQL = <<~SQL.squish
    WITH RECURSIVE tree(id, ap_id, in_reply_to_ap_id, actor_id, visibility, depth) AS (
      SELECT id, ap_id, in_reply_to_ap_id, actor_id, visibility, 0 FROM objects WHERE id = :id
      UNION ALL
      SELECT objects.id, objects.ap_id, objects.in_reply_to_ap_id, objects.actor_id, objects.visibility, tree.depth + 1
      FROM tree JOIN objects ON objects.in_reply_to_ap_id = tree.ap_id
      WHERE objects.id <> :id AND (:depth IS NULL OR tree.depth < :depth)
      ORDER BY 6 DESC, 1 ASC
      LIMIT :limit
    )
    SELECT id, ap_id, in_reply_to_ap_id, actor_id, visibility FROM tree WHERE id <> :id
  SQL

  # viewerがnilなら、ログインしていない人に見せる文脈
  def initialize(status, viewer)
    @status = status
    @viewer = viewer
  end

  # 返信先から根までの投稿を、根の側から順に返す
  def ancestors
    return [] if status.in_reply_to_ap_id.blank?

    limit = viewer ? CONTEXT_LIMIT : ANCESTORS_LIMIT
    rows = select_rows(ANCESTORS_SQL, parent: status.in_reply_to_ap_id, id: status.id, limit: limit).index_by { |row| row['ap_id'] }

    chain = []
    ap_id = status.in_reply_to_ap_id
    while (row = rows.delete(ap_id))
      chain << row
      ap_id = row['in_reply_to_ap_id']
    end
    load_visible(chain.reverse)
  end

  # 返信を、各投稿のすぐ後にその返信が続く順(同じ投稿への返信は古い順)に返す。
  # 作者が自分の投稿に返信したもの(スレッドの続き)は前に寄せる(Mastodonと同じ)
  def descendants
    limit = viewer ? CONTEXT_LIMIT : DESCENDANTS_LIMIT
    depth = viewer ? nil : DESCENDANTS_DEPTH_LIMIT
    # 上限は文脈を開いた投稿自身を含めて数えるので1つ足す(Mastodonと同じ)
    rows = select_rows(DESCENDANTS_SQL, id: status.id, depth: depth, limit: limit + 1)

    parent_actor_ids = rows.to_h { |row| [row['ap_id'], row['actor_id']] }.merge(status.ap_id => status.actor_id)
    promote_self_replies(load_visible(depth_first(rows)), parent_actor_ids)
  end

  private

  attr_reader :status, :viewer

  def select_rows(sql, binds)
    ActivityPubObject.with_connection do |connection|
      connection.select_all(ActivityPubObject.sanitize_sql_array([sql, binds]), 'StatusContextQuery').to_a
    end
  end

  def depth_first(rows)
    children = rows.group_by { |row| row['in_reply_to_ap_id'] }
    # 取り出す順の逆に積む(古い返信を先に取り出す)
    stack = children.fetch(status.ap_id, []).sort_by { |row| -row['id'].to_i }
    ordered = []
    until stack.empty?
      row = stack.pop
      ordered << row
      stack.concat(children.fetch(row['ap_id'], []).sort_by { |child| -child['id'].to_i })
    end
    ordered
  end

  # 見せる投稿だけを、並びを保って読み込む
  def load_visible(rows)
    ids = visible_rows(rows).pluck('id')
    return [] if ids.empty?

    loaded = ActivityPubObject.where(id: ids).includes(STATUS_INCLUDES).index_by(&:id)
    ids.filter_map { |id| loaded[id] }
  end

  # 見る人に見せる投稿(MastodonのStatusFilterとStatusPolicy#show?と同じ)。自分の投稿はいつも見せる。
  # ほかは、ブロック・ミュート・ドメインブロックした相手と、こちらをブロックしている相手の投稿を除き、
  # 公開範囲で見られるものだけを見せる(フォロワー限定はフォロー中かメンションされたとき、DMはメンションされたとき)。
  # 凍結したアカウントの投稿は、ほかのタイムラインと同じく除かない
  def visible_rows(rows)
    return rows.select { |row| PUBLIC_VISIBILITIES.include?(row['visibility']) } unless viewer
    return rows if rows.empty?

    actor_ids = rows.pluck('actor_id').uniq
    hidden = hidden_actor_ids(actor_ids)
    followed = viewer.follows.accepted.where(target_actor_id: actor_ids).pluck(:target_actor_id).to_set
    mentioned = mentioned_ids(rows)

    rows.select do |row|
      next true if row['actor_id'] == viewer.id
      next false if hidden.include?(row['actor_id'])

      case row['visibility']
      when *PUBLIC_VISIBILITIES then true
      when 'private' then followed.include?(row['actor_id']) || mentioned.include?(row['id'])
      when 'direct' then mentioned.include?(row['id'])
      else false
      end
    end
  end

  def hidden_actor_ids(actor_ids)
    timeline_filter = UserTimelineQuery.new(viewer)
    hidden = Actor.where(id: actor_ids).select(:id, :domain).select { |actor| timeline_filter.hidden_author?(actor) }.map(&:id)
    (hidden + viewer.blocked_by.where(actor_id: actor_ids).pluck(:actor_id)).to_set
  end

  # 公開でない投稿のうち、見る人がメンションされているもの
  def mentioned_ids(rows)
    restricted_ids = rows.reject { |row| PUBLIC_VISIBILITIES.include?(row['visibility']) }.pluck('id')
    return Set.new if restricted_ids.empty?

    Mention.where(actor_id: viewer.id, object_id: restricted_ids).pluck(:object_id).to_set
  end

  # 作者が自分の投稿に返信したものを、最初のほかの返信の前に、順を保って寄せる
  # (MastodonのStatus::ThreadingConcern#promote_by!と同じ)
  def promote_self_replies(statuses, parent_actor_ids)
    self_reply = ->(reply) { parent_actor_ids[reply.in_reply_to_ap_id] == reply.actor_id }
    insert_at = statuses.index { |reply| !self_reply.call(reply) }
    return statuses unless insert_at

    promoted, others = statuses[insert_at..].partition(&self_reply)
    statuses[0...insert_at] + promoted + others
  end
end
