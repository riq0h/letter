# frozen_string_literal: true

# 検索する人が関わった投稿(MastodonのStatusesIndexで searchable_by にその人が入る投稿)の検索。
# 自分の投稿(どの公開範囲でも)と、お気に入り・ブックマーク・ブースト・投票した投稿、メンションされた投稿を、
# 本文の部分一致で探す。検索の索引は使わず、関わり方ごとに新しい順に読んで、1ページに要る件数が集まったら止める
module SearchLibrary
  # 関わった投稿のidを新しい順に返す、関わり方ごとのSQL。actor_id で絞るのは、どの表にも他サーバの人の行があるから
  INTERACTION_ID_SQLS = [
    'SELECT object_id FROM favourites WHERE actor_id = ? ORDER BY object_id DESC',
    'SELECT object_id FROM bookmarks WHERE actor_id = ? ORDER BY object_id DESC',
    'SELECT object_id FROM reblogs WHERE actor_id = ? ORDER BY object_id DESC',
    'SELECT object_id FROM mentions WHERE actor_id = ? ORDER BY object_id DESC',
    'SELECT DISTINCT p.object_id FROM poll_votes pv INNER JOIN polls p ON p.id = pv.poll_id ' \
    'WHERE pv.actor_id = ? ORDER BY p.object_id DESC'
  ].freeze

  # 投稿(o)に検索する人が関わったか。from: で作者を絞ったときに、作者の投稿の側から確かめる
  INTERACTED_SQL = <<~SQL.squish.freeze
    (EXISTS (SELECT 1 FROM favourites WHERE actor_id = ? AND object_id = o.id)
     OR EXISTS (SELECT 1 FROM bookmarks WHERE actor_id = ? AND object_id = o.id)
     OR EXISTS (SELECT 1 FROM reblogs WHERE actor_id = ? AND object_id = o.id)
     OR EXISTS (SELECT 1 FROM mentions WHERE object_id = o.id AND actor_id = ?)
     OR EXISTS (SELECT 1 FROM polls p INNER JOIN poll_votes pv ON pv.poll_id = p.id
                WHERE p.object_id = o.id AND pv.actor_id = ?))
  SQL
  INTERACTED_BINDS = 5

  # その人が今見られる投稿(ActivityPubObject#visible_to? と同じ)。フォローをやめた人のフォロワー限定の投稿は、
  # お気に入りしていても出さない
  VISIBLE_SQL = <<~SQL.squish.freeze
    (o.visibility IN ('public', 'unlisted') OR o.actor_id = ?
     OR (o.visibility IN ('private', 'direct')
         AND EXISTS (SELECT 1 FROM mentions vm WHERE vm.object_id = o.id AND vm.actor_id = ?))
     OR (o.visibility = 'private'
         AND EXISTS (SELECT 1 FROM follows vf WHERE vf.actor_id = ? AND vf.target_actor_id = o.actor_id AND vf.accepted = 1)))
  SQL
  VISIBLE_BINDS = 3

  private

  # 関わった投稿のうち、検索語と条件に合うものを新しい順に depth 件まで返すSQLと値の組の配列。
  # author は否定でない from: のアカウント。自分なら自分の投稿だけ、ほかの人ならその人の投稿のうち関わったものだけを読む
  def library_sources(terms, id_range, filters, author, depth)
    me = current_user.id
    where, binds = library_conditions(terms, id_range, filters)
    from_objects = 'FROM objects o INNER JOIN actors a ON a.id = o.actor_id'
    own = limited_source("SELECT o.id AS object_id #{from_objects} WHERE o.actor_id = ? AND #{where}",
                         [me] + binds, 'o.id', depth)
    return [own] if author == current_user

    if author
      sql = "SELECT o.id AS object_id #{from_objects} WHERE o.actor_id = ? AND #{INTERACTED_SQL} AND #{where}"
      return [limited_source(sql, [author.id] + ([me] * INTERACTED_BINDS) + binds, 'o.id', depth)]
    end

    # 関わった投稿のidを新しい順に読み、そこから投稿を主キーで引く(CROSS JOIN で、投稿の表全体を走査しない順に固定する)。
    # LIMIT -1 は、SQLiteが副問い合わせを外に展開しないようにするため。展開されると、順に並ぶ索引の無いメンションなどで
    # 先に全件の条件を調べてから並べ替えることになり、途中で止まれない
    [own] + INTERACTION_ID_SQLS.map do |ids_sql|
      sql = "SELECT lib.object_id AS object_id FROM (#{ids_sql} LIMIT -1) lib CROSS JOIN objects o ON o.id = lib.object_id " \
            "INNER JOIN actors a ON a.id = o.actor_id WHERE #{where}"
      limited_source(sql, [me] + binds, 'lib.object_id', depth)
    end
  end

  # 関わった投稿(o)の条件と値。本文の部分一致を、見られるかの判定より先に置く
  def library_conditions(terms, id_range, filters)
    conditions = ["o.object_type IN ('Note', 'Question')"]
    binds = []
    add_like_conditions(conditions, binds, terms, 'o.content_plaintext')
    add_id_range(conditions, binds, id_range, 'o.id')
    conditions.concat(filters[0])
    binds.concat(filters[1])
    conditions << VISIBLE_SQL
    binds.concat([current_user.id] * VISIBLE_BINDS)
    [conditions.join(' AND '), binds]
  end

  # 検索する人がブロック・ミュート・ドメインブロックした相手の投稿を除く条件と値
  # (MastodonのStatusFilterと同じ。UserTimelineQuery#exclude_hidden_authors と同じ相手を除く)
  def hidden_author_filters
    return [[], []] if current_user.nil?

    conditions = []
    binds = []
    hidden_ids = current_user.blocked_actors.pluck(:id) + current_user.muted_actors.pluck(:id)
    if hidden_ids.any?
      conditions << 'o.actor_id NOT IN (?)'
      binds << hidden_ids
    end
    domains = current_user.domain_blocks.pluck(:domain).map(&:downcase).uniq - [Actor::INVALID_HANDLE_DOMAIN]
    if domains.any?
      conditions << '(a.domain IS NULL OR LOWER(a.domain) NOT IN (?)) AND (a.server_host IS NULL OR a.server_host NOT IN (?))'
      binds.push(domains, domains)
    end
    [conditions, binds]
  end
end
