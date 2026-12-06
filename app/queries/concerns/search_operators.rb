# frozen_string_literal: true

# 投稿の検索の演算子。書き方と意味はMastodonの SearchQueryTransformer と同じにし、このサーバの投稿の検索で
# 扱えるものを扱う:
# - from:me・from:ユーザ名(このサーバのアカウント)。from:me は自分の投稿(公開・未収載・フォロワー限定)から探す
# - has:・is: media・image・video・audio・poll・sensitive・reply・quote
# - before:・after:・during: 日付(このサーバの時刻帯の日付。after: はその日の翌日から)
# - language: 言語
# 先頭に - を付けると、その条件に合わない投稿にする。ほかの「名前:値」は、ふつうの検索語として扱う。
# 検索語が無いときは、from:me のときだけ探す(Mastodonと同じ)
module SearchOperators
  SUPPORTED_PREFIXES = %w[from has is before after during language].freeze
  CLAUSE_RE = /\A(-)?([a-z]+):(\S+)\z/i
  OWN_POST_VISIBILITIES = %w[public unlisted private].freeze

  # has:・is: で絞る性質(Mastodonの Status#searchable_properties のうち、ここで分かるもの)
  PROPERTY_CONDITIONS = {
    'media' => 'EXISTS (SELECT 1 FROM media_attachments m WHERE m.object_id = o.id)',
    'image' => "EXISTS (SELECT 1 FROM media_attachments m WHERE m.object_id = o.id AND m.media_type = 'image')",
    'video' => "EXISTS (SELECT 1 FROM media_attachments m WHERE m.object_id = o.id AND m.media_type = 'video')",
    'audio' => "EXISTS (SELECT 1 FROM media_attachments m WHERE m.object_id = o.id AND m.media_type = 'audio')",
    'poll' => 'EXISTS (SELECT 1 FROM polls p WHERE p.object_id = o.id)',
    'sensitive' => 'o.sensitive = 1',
    'reply' => 'o.in_reply_to_ap_id IS NOT NULL',
    'quote' => 'EXISTS (SELECT 1 FROM quote_posts q WHERE q.object_id = o.id)'
  }.freeze

  private

  def search_operators?
    search_terms.any? { |token| operator_clause(token) }
  end

  def search_with_operators
    filters = operator_filters
    return [] if filters.nil?

    terms = search_terms.reject { |token| operator_clause(token) }
    if own_posts_search?
      load_posts(execute_id_query(own_posts_sql(terms, filters)))
    else
      load_posts(matching_object_ids(terms: terms, filters: filters))
    end
  end

  # 演算子の語なら [否定か, 名前, 値]。扱わない名前の語は nil(ふつうの検索語)
  def operator_clause(token)
    match = token.match(CLAUSE_RE)
    return unless match && SUPPORTED_PREFIXES.include?(match[2].downcase)

    [match[1] == '-', match[2].downcase, match[3]]
  end

  # 演算子の条件と値の組。合う投稿が無いと分かるとき(知らないアカウント・読めない日付など)は nil
  def operator_filters
    conditions = []
    binds = []
    search_terms.each do |token|
      negated, prefix, value = operator_clause(token)
      next if prefix.nil? || (prefix == 'from' && !negated && own_posts_value?(value))

      sql, values = operator_condition(prefix, value)
      if sql.nil?
        next if negated

        return nil
      end

      conditions << (negated ? "NOT (#{sql})" : sql)
      binds.concat(values)
    end
    [conditions, binds]
  end

  def operator_condition(prefix, value)
    case prefix
    when 'has', 'is' then [PROPERTY_CONDITIONS[value.downcase], []]
    when 'from' then author_condition(value)
    when 'language' then ['o.language = ?', [value.downcase]]
    else date_condition(prefix, value)
    end
  end

  def author_condition(value)
    actor = search_author(value)
    actor && ['o.actor_id = ?', [actor.id]]
  end

  # from: のアカウント。me はログイン中のアカウント。ほかはこのサーバのアカウントだけ(他サーバの投稿は検索に載らない)
  def search_author(value)
    return current_user if value.casecmp?('me')

    username, domain = value.delete_prefix('@').split('@', 2)
    return if domain.present? && !domain.casecmp?(Rails.application.config.activitypub.domain)

    Actor.find_by(username: username, local: true)
  end

  # 日付の条件(その日の始まりから。after: はその日の翌日から、during: はその日だけ)
  def date_condition(prefix, value)
    date = Date.iso8601(value)
    day_start = date.in_time_zone.beginning_of_day
    next_day_start = (date + 1).in_time_zone.beginning_of_day

    case prefix
    when 'before' then ['o.published_at < ?', [day_start]]
    when 'after' then ['o.published_at >= ?', [next_day_start]]
    else ['o.published_at >= ? AND o.published_at < ?', [day_start, next_day_start]]
    end
  rescue Date::Error
    nil
  end

  # from:me で、自分の投稿から探すか
  def own_posts_search?
    search_terms.any? do |token|
      negated, prefix, value = operator_clause(token)
      prefix == 'from' && !negated && own_posts_value?(value)
    end
  end

  def own_posts_value?(value)
    current_user.present? && search_author(value) == current_user
  end

  # 自分の投稿は、検索の索引(公開の投稿だけ)ではなく、投稿そのものの本文から探す
  def own_posts_sql(terms, filters)
    conditions = ['o.actor_id = ?', "o.object_type IN ('Note', 'Question')", 'o.visibility IN (?)']
    binds = [current_user.id, OWN_POST_VISIBILITIES]
    terms.each do |term|
      conditions << "o.content_plaintext LIKE ? ESCAPE '\\'"
      binds << "%#{ActiveRecord::Base.sanitize_sql_like(term)}%"
    end
    conditions.concat(filters[0])
    binds.concat(filters[1])

    sql = <<~SQL.squish
      SELECT o.id AS object_id
      FROM objects o
      WHERE #{conditions.join(' AND ')}
      ORDER BY o.id DESC
      LIMIT ? OFFSET ?
    SQL
    [sql, *binds, limit, offset]
  end
end
