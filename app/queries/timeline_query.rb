# frozen_string_literal: true

class TimelineQuery
  # タグのタイムラインのany・all・noneのそれぞれで使うタグの数の上限(MastodonのTagFeed::LIMIT_PER_MODEは4。その2倍)
  TAG_LIMIT_PER_MODE = 8
  # ホームのフィードを1回に読む件数の下限と、読み足す回数の上限。1回に読むのは、まだ足りない件数にその4分の1の
  # 余裕(見せないものを除くぶん)を足した数。読んだエントリは投稿と関連をすべて読み込むので、多めに読みすぎない
  FEED_READ_SIZE = 40
  FEED_READ_ROUNDS = 5
  # 公開タイムラインで、自分だけで続けたスレッドかを確かめるために返信先をたどる段数の上限
  SELF_THREAD_DEPTH = 100

  def initialize(user, params = {})
    @user = user
    @params = params
  end

  def build_home_timeline
    if HomeFeedManager.populated?
      build_home_timeline_from_feed
    else
      build_home_timeline_legacy
    end
  end

  def build_home_timeline_legacy
    followed_ids = user.followed_actors.pluck(:id) + [user.id]

    statuses = base_timeline_query.where(actor_id: followed_ids)

    # フォロー中タグの投稿を追加
    followed_tag_ids = user.followed_tags.pluck(:tag_id)
    if followed_tag_ids.any?
      tagged = ObjectTag.where(tag_id: followed_tag_ids)
                        .joins(:object)
                        .where(objects: { visibility: 'public', object_type: %w[Note Question] })
                        .select(:object_id)
      statuses = statuses.or(base_timeline_query.where(objects: { id: tagged }))
    end
    statuses = statuses.where.not(actor_id: exclusive_list_member_ids) if exclusive_list_member_ids.any?

    statuses = apply_requested_filters(paginate(statuses, limit * 2))
    reblog_actor_ids = followed_ids - HomeFeedManager.hidden_reblog_actor_ids - exclusive_list_member_ids
    reblogs = filter?(:exclude_reblogs) ? [] : fetch_reblogs(reblog_actor_ids)

    MergedTimeline.merge(statuses, reblogs, limit, oldest_first: cursor[:min_id].present?).to_a
  end

  # フィードを新しい順(min_id があるときは min_id のすぐ新しい側から古い順)に読み、見せないもの(DMや知らない相手への
  # 返信など)を除いてlimit件そろえる。除いたぶんは続きを読み足すので、まだ続きがあるのに少なく返すことが減る
  #
  # フィードは新しい側の一定件数だけを持つ(TrimHomeFeedJob)。古い方へ読み進めてフィードが尽きたら、その先は
  # データベースから読む(Mastodonはフィードの範囲で終わる。letterは作り直した直後のフィードが短いので補う)
  def build_home_timeline_from_feed
    position = cursor
    items = []
    exhausted = false

    FEED_READ_ROUNDS.times do
      missing = limit - items.size
      read_size = [missing + (missing / 4), FEED_READ_SIZE].max
      entries = feed_entries_page(position, read_size)
      items.concat(visible_feed_items(entries))
      exhausted = entries.size < read_size
      position = position.merge((position[:min_id] ? :min_id : :max_id) => entries.last.sort_id) if entries.any?
      break if items.size >= limit || exhausted
    end

    items = items.first(limit)
    return items.reverse if cursor[:min_id]

    items.concat(older_items_from_database(position[:max_id], limit - items.size)) if exhausted && items.size < limit
    items
  end

  # フィードの最も古いエントリ(max_id)より古い投稿とブーストを、データベースから count 件まで。
  # since_id のある読み込みは、フィードの範囲で終わるので補わない
  def older_items_from_database(max_id, count)
    return [] if max_id.blank? || cursor[:since_id]

    older_params = params.merge(max_id: max_id, min_id: nil, since_id: nil)
    self.class.new(user, older_params).build_home_timeline_legacy.first(count)
  end

  def build_public_timeline
    # 部分インデックスをINDEXED BYで明示する。SQLite 3.46/3.49のプランナは
    # 部分インデックスを過小評価し、複合インデックス+全件ソート
    # （ローカルTLで実測6.4秒、連合TLで2〜5.5秒）を選んでしまう。
    # 各インデックスは20260611000001/000004で作成。削除時はここも要修正
    index = local_only? ? 'idx_objects_local_id_desc' : 'idx_objects_public_id_desc'
    paginate(public_timeline_scope.from(Arel.sql(%("objects" INDEXED BY "#{index}"))), limit)
  end

  def build_hashtag_timeline(hashtag_name)
    statuses = hashtag_timeline_scope(hashtag_name)
    paginate(statuses, limit, column: hashtag_order_column(statuses))
  end

  # リストのメンバーの投稿とブースト(MastodonのListFeedと同じ)
  def build_list_timeline(list)
    member_ids = list.list_memberships.pluck(:actor_id)
    return [] if member_ids.empty?

    statuses = paginate(list_timeline_scope(list), limit * 2)
    merge_list_items(statuses, fetch_reblogs(member_ids - HomeFeedManager.hidden_reblog_actor_ids))
  end

  # 各タイムラインに載る投稿の条件(並び順・件数・ページングを除く)。ストリーミングで、
  # 新しい投稿がそのタイムラインに載るかを確かめるのにも使う。
  # local・remote・only_mediaの絞り込みと返信の扱いはMastodonのPublicFeedと同じ。返信は、作者が自分だけで
  # 続けたスレッドのものだけを載せ、ホームの返信の規則は掛けない(ログインしていてもいなくても同じ投稿が並ぶ)
  def public_timeline_scope
    apply_feed_filters(without_replies(base_timeline_query(home_replies: false).where(visibility: 'public')))
  end

  # タグのタイムライン。any・all・noneのタグと、local・remote・only_mediaの絞り込みはMastodonのTagFeedと同じ。
  # 載せるのは公開の投稿だけで、ホームの返信の規則は掛けない(MastodonのTagFeedと同じ。ログインしていても
  # いなくても同じ投稿が並ぶ。タグのストリーミングも公開の投稿だけを流す)
  def hashtag_timeline_scope(hashtag_name)
    tag = Tag.find_normalized(hashtag_name)
    return ActivityPubObject.none unless tag

    statuses = base_timeline_query(home_replies: false).where(visibility: 'public')
    apply_feed_filters(apply_tag_filters(statuses, tag))
  end

  def list_timeline_scope(list)
    member_ids = list.list_memberships.pluck(:actor_id)
    return ActivityPubObject.none if member_ids.empty?

    apply_list_replies_policy(base_timeline_query(home_replies: false).where(actor_id: member_ids), list, member_ids)
  end

  # ストリーミング用: ホームに加わった1件(sort_id)を、ホームのタイムラインと同じ条件で見せるか。
  # 見せるなら、その投稿かブーストを返す
  def home_feed_item(sort_id)
    entry = visible_feed_entries.find_by(sort_id: sort_id.to_s)
    return unless entry
    return load_reblogs_from_entries([entry]).first if entry.reblog_id

    apply_ruby_filters(load_statuses_from_entries([entry]), user).first
  end

  # ストリーミング用: 投稿がホームに(ブーストされた形も含めて)出ているか
  def home_feed_includes?(status_id)
    actor_ids = visible_feed_entries.where(object_id: status_id.to_s).distinct.pluck(:actor_id)
    return false if actor_ids.empty?
    # エントリの持ち主(作者かブーストした人)のうち、ドメインブロックしていない人が1人はいること
    return false unless Actor.where(id: actor_ids).any? { |actor| !timeline_filter.hidden_author?(actor) }

    !timeline_filter.hidden_author?(ActivityPubObject.find_by(id: status_id)&.actor)
  end

  private

  attr_reader :user, :params

  def limit
    params[:limit] || 20
  end

  def timeline_filter
    @timeline_filter ||= UserTimelineQuery.new(user)
  end

  # localとremoteを両方指定したときは、どちらにも絞らない(MastodonのPublicFeedと同じ)
  def local_only?
    filter?(:local) && !filter?(:remote)
  end

  def remote_only?
    filter?(:remote) && !filter?(:local)
  end

  # 返信でない投稿と、作者が自分だけで続けたスレッドの返信だけにする(Mastodonの Status.without_replies と同じ)。
  # 返信先を同じ作者の投稿だけでたどり、返信でない投稿に行き着くものを載せる。ほかの人への返信に自分で続けた
  # ものは、ほかの人宛のままなので載せない(Mastodonの Status#carried_over_reply_to_account_id と同じ)。
  # 途中の投稿が手元に無いものも、相手が分からないので載せない。たどるのは SELF_THREAD_DEPTH 段まで
  def without_replies(statuses)
    statuses.where(
      'objects.in_reply_to_ap_id IS NULL OR EXISTS (' \
      'WITH RECURSIVE thread(reply_to, depth) AS (' \
      'SELECT objects.in_reply_to_ap_id, 0 ' \
      'UNION ALL ' \
      'SELECT parents.in_reply_to_ap_id, thread.depth + 1 FROM thread ' \
      'JOIN objects parents ON parents.ap_id = thread.reply_to AND parents.actor_id = objects.actor_id ' \
      'WHERE thread.depth < ?) ' \
      'SELECT 1 FROM thread WHERE reply_to IS NULL)',
      SELF_THREAD_DEPTH
    )
  end

  def apply_feed_filters(statuses)
    statuses = statuses.where(local: true) if local_only?
    statuses = statuses.where(local: false) if remote_only?
    statuses = statuses.with_attached_media if filter?(:only_media)
    statuses
  end

  # 指定のタグかanyのタグのどれかが付き、allのタグがすべて付き、noneのタグが1つも付いていない投稿。
  # 指定のタグもanyの1つに数える。anyのタグが2つ以上あるときは、そのうち複数が付いた投稿が重ならないように
  # 投稿ごとにまとめる
  def apply_tag_filters(statuses, tag)
    any_ids = [tag.id] | tag_ids_for([tag.name, *tag_names(:any)])
    statuses = statuses.joins(:object_tags).where(object_tags: { tag_id: any_ids })
    statuses = statuses.group('objects.id') if any_ids.size > 1
    all_ids = tag_ids_for(tag_names(:all))
    statuses = statuses.tagged_with_all(all_ids) if all_ids.any?
    none_ids = tag_ids_for(tag_names(:none))
    statuses = statuses.tagged_with_none(none_ids) if none_ids.any?
    statuses
  end

  # any・all・noneは、配列でも1つの値でも受け取る
  def tag_names(key)
    Array(params[key]).grep(String)
  end

  # 1つの指定(any・all・none)で使うのは、名前の先頭からTAG_LIMIT_PER_MODE個まで。
  # このサーバに無いタグは無視する(MastodonのTagFeed#tags_forと同じ)
  def tag_ids_for(names)
    names.uniq.first(TAG_LIMIT_PER_MODE).filter_map { |name| Tag.find_normalized(name)&.id }.uniq
  end

  # home_replies: false なら、ホームの返信の規則(UserTimelineQuery#exclude_unwanted_replies)を掛けない
  def base_timeline_query(home_replies: true)
    query = ActivityPubObject.joins(:actor)
                             .includes(ActivityPubObject::STATUS_INCLUDES)
                             .where(object_type: %w[Note Question])
                             .where(is_pinned_only: false)
                             .order('objects.id DESC')

    query = UserTimelineQuery.new(user).apply(query, replies: home_replies) if user
    query
  end

  # actor_idsの人のブースト。ブーストした人と元の投稿の作者を、ブロック・ミュート・ドメインブロックしていれば除く
  def fetch_reblogs(actor_ids)
    reblogs = Reblog.joins(:actor, :object)
                    .where(actor_id: actor_ids)
                    .where(objects: { visibility: %w[public unlisted] })
                    .includes(object: ActivityPubObject::STATUS_INCLUDES,
                              actor: { avatar_attachment: :blob, header_attachment: :blob })
    reblogs = timeline_filter.exclude_hidden_authors(reblogs)
    reblogs = timeline_filter.exclude_hidden_reblogs(reblogs)
    IdPagination.reblog_page(reblogs, limit * 2, **cursor)
  end

  # リクエストのページ位置(max_id・since_id・min_id)
  def cursor
    @cursor ||= { max_id: params[:max_id].presence, since_id: params[:since_id].presence, min_id: params[:min_id].presence }
  end

  # 投稿をIDでページングし、新しい順の配列で返す
  def paginate(statuses, count, column: ActivityPubObject.arel_table[:id])
    IdPagination.page(statuses, count, **cursor, column: column)
  end

  # タグのタイムラインを並べる列。タグが1つのときは、タグの行(object_tags)の投稿のIDで並べる。
  # 値は投稿のIDと同じで、索引(tag_id, object_id)を新しい順にたどって必要な件数で読み終えられる
  # (objects.id で並べると、SQLiteはそのタグの投稿をすべて読んでから並べ替える)。
  # anyのタグが複数あって投稿ごとにまとめるときは、投稿のIDで並べる
  def hashtag_order_column(statuses)
    return ActivityPubObject.arel_table[:id] if statuses.group_values.any? || statuses.joins_values.exclude?(:object_tags)

    ObjectTag.arel_table[:object_id]
  end

  # フィードベースのタイムライン構築用ヘルパー

  # フィードの1回ぶん。position に min_id があればそのすぐ新しい側から古い順、無ければ新しい順
  def feed_entries_page(position, count)
    entries = visible_feed_entries
    entries = entries.where(reblog_id: nil) if filter?(:exclude_reblogs)
    lower = position[:min_id] || position[:since_id]

    entries = entries.where(sort_id: ...(position[:max_id].to_s)) if position[:max_id]
    entries = entries.where('sort_id > ?', lower.to_s) if lower
    entries.order(sort_id: position[:min_id] ? :asc : :desc).limit(count).to_a
  end

  # フィードのエントリを投稿とブーストにし、ホームに見せるものだけをエントリの並びのまま返す
  def visible_feed_items(entries)
    return [] if entries.empty?

    statuses = load_statuses_from_entries(entries.select { |e| e.reblog_id.nil? })
    reblogs = load_reblogs_from_entries(entries.reject { |e| e.reblog_id.nil? })
    statuses = apply_requested_filters(apply_ruby_filters(statuses, user))

    items_by_sort_id = statuses.index_by { |status| status.id.to_s }
    reblogs.each { |reblog| items_by_sort_id[reblog.timeline_id] = reblog }
    entries.filter_map { |entry| items_by_sort_id[entry.sort_id] }
  end

  # ブロック・ミュートした相手と排他のリストのメンバーのものを除いたホームのフィード。ドメインブロックは、
  # フィードがアカウントのドメインを持たないので、投稿とブーストを読み込んでから作者とブーストした人で除く
  # (load_statuses_from_entries・load_reblogs_from_entries)。ブロックしたドメインの既知のアカウントを
  # すべて調べてIDを並べることはしない
  def visible_feed_entries
    entries = HomeFeedEntry.all

    blocked_ids = user.blocked_actors.pluck(:id)
    muted_ids = user.muted_actors.pluck(:id)
    entries = entries.where.not(actor_id: blocked_ids) if blocked_ids.any?
    entries = entries.where.not(actor_id: muted_ids) if muted_ids.any?

    entries = entries.where.not(actor_id: exclusive_list_member_ids) if exclusive_list_member_ids.any?
    entries
  end

  def load_statuses_from_entries(entries)
    return [] if entries.empty?

    object_ids = entries.map(&:object_id)
    ActivityPubObject.joins(:actor)
                     .includes(ActivityPubObject::STATUS_INCLUDES)
                     .where(id: object_ids)
                     .reject { |status| timeline_filter.hidden_author?(status.actor) }
  end

  def load_reblogs_from_entries(entries)
    return [] if entries.empty?

    reblog_ids = entries.map(&:reblog_id)
    reblogs = Reblog.joins(:actor, :object)
                    .includes(object: ActivityPubObject::STATUS_INCLUDES,
                              actor: { avatar_attachment: :blob, header_attachment: :blob })
                    .where(id: reblog_ids)
                    .to_a
    # ブーストした人と元の投稿の作者のどちらかを隠していれば除く
    reblogs.reject { |reblog| timeline_filter.hidden_author?(reblog.actor) || timeline_filter.hidden_author?(reblog.object.actor) }
  end

  def apply_ruby_filters(statuses, user)
    followed_ids = user.followed_actors.pluck(:id) + [user.id]
    reply_actor_ids = bulk_resolve_reply_actor_ids(statuses)

    statuses.reject do |s|
      # DMフィルタ
      s.visibility == 'direct' ||
        # リプライフィルタ(UserTimelineQuery#exclude_unwanted_replies と同じ規則): 返信先の作者が自分でも
        # フォロー中の人でもなく(返信先の投稿が手元に無いものを含む)、自分宛のメンションも無い返信は除外
        (s.in_reply_to_ap_id.present? &&
         s.mentions.none? { |m| m.actor_id == user.id } &&
         followed_ids.exclude?(reply_actor_ids[s.in_reply_to_ap_id]))
    end
  end

  # Mastodon 5.0互換のホームTLフィルタ(GET /api/v1/timelines/home の exclude_* パラメータ)。
  # exclude_direct はletterでは常にDMを除外しているため追加処理なし
  def apply_requested_filters(statuses)
    statuses = statuses.reject { |s| s.in_reply_to_ap_id.present? } if filter?(:exclude_replies)
    if filter?(:exclude_quotes) && statuses.any?
      quoting_ids = QuotePost.where(object_id: statuses.map(&:id)).pluck(:object_id).to_set
      statuses = statuses.reject { |s| quoting_ids.include?(s.id) }
    end
    statuses
  end

  def filter?(key)
    ActiveModel::Type::Boolean.new.cast(params[key]) == true
  end

  def bulk_resolve_reply_actor_ids(statuses)
    ap_ids = statuses.filter_map(&:in_reply_to_ap_id).uniq
    return {} if ap_ids.empty?

    ActivityPubObject.where(ap_id: ap_ids).pluck(:ap_id, :actor_id).to_h
  end

  # 排他のリスト(exclusive)のメンバー。その人の投稿とブーストはホームに出さない(MastodonのFeedManager#filter_from_homeと同じ。
  # 自分の投稿は除かない)。Mastodonと違い、フォロー中のハッシュタグの投稿でも出さず、メンバーにする前からホームにあった分も出さない
  def exclusive_list_member_ids
    @exclusive_list_member_ids ||= ListMembership.joins(:list).where(lists: { actor_id: user.id, exclusive: true })
                                                 .where.not(actor_id: user.id).distinct.pluck(:actor_id)
  end

  # リストに出す返信(MastodonのFeedManager#filter_from_list?とfilter_from_homeと同じ)。返信でない投稿、
  # 作者が自分の投稿に返したもの(スレッドの続き)、こちらの投稿への返信は出す。ほかの人への返信は、replies_policyが
  # followedならフォロー中の相手への返信、listならこのリストのメンバーへの返信だけを出し、noneなら出さない。
  # 返信先が手元に無い返信は、相手が分からないので出さない
  def apply_list_replies_policy(statuses, list, member_ids)
    targets = [user.id]
    targets += user.followed_actors.pluck(:id) if list.replies_policy == 'followed'
    targets += member_ids if list.replies_policy == 'list'

    statuses.where(
      'objects.in_reply_to_ap_id IS NULL OR EXISTS (SELECT 1 FROM objects parents WHERE parents.ap_id = objects.in_reply_to_ap_id ' \
      'AND (parents.actor_id = objects.actor_id OR parents.actor_id IN (?)))',
      targets
    )
  end

  # リストの投稿とブーストを新しい順に並べ、limit件を返す(min_id のページでは、古い方からlimit件)。同じ投稿は、
  # 読み込んだ範囲で最も古いもの(元の投稿か最初のブースト)だけを出す(MastodonのFeedManager#add_to_feedがブーストを
  # まとめるのと同じ考え方。Mastodonは新しい方から80件の範囲でまとめる)。読み切らなかった方の、読んだ端より先の分は
  # 返さない(もう片方の、まだ読んでいないものとの前後が分からない)
  def merge_list_items(statuses, reblogs)
    sort_key = ->(item) { (item.is_a?(Reblog) ? item.timeline_id : item.id).to_i }
    seen = Set.new
    items = (statuses + reblogs).sort_by(&sort_key)
                                .select { |item| seen.add?((item.is_a?(Reblog) ? item.object.id : item.id).to_s) }
    unfinished = [statuses, reblogs].select { |rows| rows.size >= limit * 2 }

    if cursor[:min_id]
      newest_read = unfinished.map { |rows| sort_key.call(rows.first) }.min
      items = items.select { |item| sort_key.call(item) <= newest_read } if newest_read
      items.first(limit).reverse
    else
      oldest_read = unfinished.map { |rows| sort_key.call(rows.last) }.max
      items = items.select { |item| sort_key.call(item) >= oldest_read } if oldest_read
      items.last(limit).reverse
    end
  end
end
