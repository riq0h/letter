# frozen_string_literal: true

# 既知のアカウントを名前で探す。検索API(/api/v2/search)とアカウント検索(/api/v1/accounts/search)の両方が使う。
# MastodonのAccountSearchServiceと同じく、
# - 先頭の @ は外す
# - user@domain の形がそろっていれば、そのアカウントを先頭に置く(resolve のときは、未知なら取りに行く)
# - それ以外は名前で探し、フォロー中の相手と、一致・前方一致を上に並べる
# Mastodonは前方一致だけで探すが、日本語の表示名には語の区切りが無いので、ユーザ名・表示名の途中の一致でも探す。
# 全アカウントの途中の一致は、凍結されていないアカウントのユーザ名と表示名だけを持つ全文検索表(actor_search)で探す
class AccountSearchService
  DEFAULT_LIMIT = 40
  MAX_LIMIT = 160

  # これより先の offset には何も返さない(候補を limit + offset 件まで読み込んでから並べるため)
  MAX_OFFSET = 1000

  # 前方一致の範囲の上端に付ける、UTF-8で最も大きい文字
  RANGE_END = "\u{10FFFF}"

  # trigramの索引に載る語の最短の長さ(これより短い語は MATCH で1件も一致しない)
  TRIGRAM_MIN_LENGTH = 3

  CONTAINING_ORDER = <<~SQL.squish
    CASE WHEN lower(actors.username) = :exact THEN 0
         WHEN actors.username LIKE :prefix ESCAPE '\\' THEN 1
         WHEN actors.display_name LIKE :prefix ESCAPE '\\' THEN 2
         ELSE 3 END, length(actors.username), actors.id
  SQL

  # actor_search から、CONTAINING_ORDER と同じ順で上位のアカウントのidを取り出す。%s には一致の条件が入る
  SUBSTRING_SQL = <<~SQL.squish
    SELECT rowid FROM actor_search
    WHERE %s
    ORDER BY CASE WHEN lower(username) = :exact THEN 0
                  WHEN username LIKE :prefix ESCAPE '\\' THEN 1
                  WHEN display_name LIKE :prefix ESCAPE '\\' THEN 2
                  ELSE 3 END, length(username), rowid
    LIMIT :limit
  SQL
  SUBSTRING_MATCH = 'actor_search MATCH :phrase'
  SUBSTRING_LIKE = "(username LIKE :contains ESCAPE '\\' OR display_name LIKE :contains ESCAPE '\\')"
  private_constant :CONTAINING_ORDER, :SUBSTRING_SQL, :SUBSTRING_MATCH, :SUBSTRING_LIKE

  # 負数は絶対値にする(Mastodonのlimit_paramと同じ)。省略と0は既定の件数にし、上限に収める
  def self.clamp_limit(value, default: DEFAULT_LIMIT, max: MAX_LIMIT)
    limit = value.to_i.abs
    limit.zero? ? default : [limit, max].min
  end

  def initialize(viewer, remote_resolver: nil)
    @viewer = viewer
    @remote_resolver = remote_resolver
  end

  def call(query, limit: DEFAULT_LIMIT, offset: 0, resolve: false, following: false)
    @query = query.to_s.delete("\u0000").strip.delete_prefix('@')
    @folded = @query.downcase(:ascii)
    @offset = [offset.to_i, 0].max
    @fetch_size = limit.to_i + @offset
    @resolve = resolve
    @following = following && @viewer.present?
    return [] if @query.blank? || limit.to_i < 1 || @offset > MAX_OFFSET

    results = [exact_match, *ranked(candidates)].compact.uniq(&:id)
    results[@offset, limit.to_i] || []
  end

  private

  def handle_query?
    @query.include?('@')
  end

  def handle_parts
    username, domain = @query.split('@', 2)
    [username.to_s, domain.to_s]
  end

  def local_domain?(domain)
    domain.casecmp?(Rails.application.config.activitypub.domain)
  end

  # user@domain がそろっているときの、そのアカウント。
  # 既知ならそれを返し、未知で resolve のときだけ相手のサーバに問い合わせる
  def exact_match
    identifier = AccountIdentifier.parse_handle(@query)
    return nil unless identifier

    match = Actor.find_handle(identifier.username, identifier.domain)
    match ||= remote_resolver.resolve_remote_account(identifier.to_s) if @resolve && !local_domain?(identifier.domain)
    return nil if match.nil? || match.suspended?
    return nil if @following && following_ids([match.id]).exclude?(match.id)

    match
  end

  def remote_resolver
    @remote_resolver ||= Search::RemoteResolverService.new
  end

  def candidates
    if handle_query?
      handle_candidates
    elsif @following
      take(containing(@viewer.following))
    else
      related_candidates + prefix_candidates + substring_candidates
    end
  end

  # user@dom のように途中まで書かれた表記: ユーザ名は一致、ドメインは前方一致で探す
  def handle_candidates
    username, domain = handle_parts
    return [] if username.blank?

    scope = base_scope.where('lower(username) = ?', username.downcase(:ascii))
    scope = if domain.blank?
              scope
            elsif local_domain?(domain)
              scope.where(local: true)
            else
              scope.where(local: false).where(domain: prefix_range(domain.downcase))
            end
    take(scope)
  end

  # フォロー中とフォロワーからは、ユーザ名・表示名の途中の一致と、ドメインの前方一致でも探す
  def related_candidates
    return [] unless @viewer

    take(containing(@viewer.following)) + take(containing(@viewer.followers))
  end

  # 全アカウントから、索引の効く前方一致(ユーザ名・表示名・ドメイン)で探す
  def prefix_candidates
    take(searchable(Actor.where('lower(username) >= ? AND lower(username) < ?', @folded, @folded + RANGE_END))
           .order(Arel.sql('lower(username)'))) +
      take(searchable(Actor.where('lower(display_name) >= ? AND lower(display_name) < ?', @folded, @folded + RANGE_END))
             .order(Arel.sql('lower(display_name)'))) +
      take(searchable(Actor.where(domain: prefix_range(@folded))).order(:domain))
  end

  # 全アカウントから、ユーザ名・表示名の途中の一致で探す。
  # 3文字以上は trigram の索引で探す。3文字未満は索引に載らないので、検索表のユーザ名と表示名だけを
  # 順に読んで部分一致で探す(actors の大きな行は読まない)。どちらも上位の fetch_size 件だけを取り出す
  def substring_candidates
    pattern = ActiveRecord::Base.sanitize_sql_like(@query)
    binds = { exact: @folded, prefix: "#{pattern}%", contains: "%#{pattern}%", limit: @fetch_size,
              phrase: "\"#{@query.gsub('"', '""')}\"" }
    condition = @query.length >= TRIGRAM_MIN_LENGTH ? SUBSTRING_MATCH : SUBSTRING_LIKE
    ids = Actor.connection.select_values(Actor.sanitize_sql_array([format(SUBSTRING_SQL, condition), binds]))
    searchable(Actor.where(id: ids)).to_a
  rescue ActiveRecord::StatementInvalid => e
    Rails.logger.warn "Account substring search failed: #{e.message}"
    []
  end

  # 件数で切っても前方一致の相手が残るように、ranked と同じ順(ユーザ名の一致、ユーザ名の前方一致、
  # 表示名の前方一致、それ以外)に並べて返す
  def containing(scope)
    pattern = ActiveRecord::Base.sanitize_sql_like(@query)
    binds = { exact: @folded, contains: "%#{pattern}%", prefix: "#{pattern}%" }
    searchable(scope).where(
      "actors.username LIKE :contains ESCAPE '\\' OR actors.display_name LIKE :contains ESCAPE '\\' " \
      "OR actors.domain LIKE :prefix ESCAPE '\\'", binds
    ).order(Arel.sql(ActiveRecord::Base.sanitize_sql_array([CONTAINING_ORDER, binds])))
  end

  def base_scope
    searchable(@following ? @viewer.following : Actor.all)
  end

  # 凍結されたアカウントは出さない(Mastodonと同じ)
  def searchable(scope)
    scope.where(actors: { suspended: [false, nil] })
  end

  def prefix_range(prefix)
    prefix...(prefix + RANGE_END)
  end

  def take(scope)
    scope.limit(@fetch_size).to_a
  end

  # フォロー中、フォロワー、それ以外の順。同じ中では、ユーザ名の一致、ユーザ名の前方一致、
  # 表示名の前方一致、それ以外の順に並べる
  def ranked(actors)
    actors = actors.uniq(&:id)
    return actors if actors.size < 2

    ids = actors.map(&:id)
    following = following_ids(ids)
    followers = follower_ids(ids)
    actors.sort_by do |actor|
      relation = if following.include?(actor.id)
                   0
                 else
                   followers.include?(actor.id) ? 1 : 2
                 end
      [relation, match_rank(actor), actor.username.to_s.length, actor.id]
    end
  end

  def match_rank(actor)
    name = handle_query? ? handle_parts.first.downcase(:ascii) : @folded
    username = actor.username.to_s.downcase(:ascii)
    return 0 if username == name
    return 1 if username.start_with?(name)
    return 2 if actor.display_name.to_s.downcase(:ascii).start_with?(name)

    3
  end

  def following_ids(ids)
    return Set.new unless @viewer

    Follow.where(actor_id: @viewer.id, target_actor_id: ids, accepted: true).pluck(:target_actor_id).to_set
  end

  def follower_ids(ids)
    return Set.new unless @viewer

    Follow.where(target_actor_id: @viewer.id, actor_id: ids, accepted: true).pluck(:actor_id).to_set
  end
end
