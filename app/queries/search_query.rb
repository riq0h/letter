# frozen_string_literal: true

class SearchQuery
  include SearchOperators
  include SearchLibrary

  # trigramの索引に載る語の最短の長さ(これより短い語は MATCH で1件も一致しない)
  TRIGRAM_MIN_LENGTH = 3
  NO_FILTERS = [[].freeze, [].freeze].freeze
  NO_ID_RANGE = [nil, nil].freeze

  attr_accessor :query, :since_time, :until_time, :limit, :offset, :current_user

  def initialize(attributes = {})
    @query = attributes[:query]
    @since_time = attributes[:since_time]
    @until_time = attributes[:until_time]
    @limit = attributes[:limit] || 30
    @offset = attributes[:offset] || 0
    @current_user = attributes[:current_user]
  end

  # 検索語と演算子に合う投稿を新しい順に返す。演算子が無ければ、このサーバの公開の投稿と、
  # 検索する人が関わった投稿(SearchLibrary)の両方から探す(Mastodonと同じ)
  def search
    return [] if query.blank?

    filters = operator_filters
    return [] if filters.nil?

    terms = plain_search_terms
    return [] if terms.empty? && !search_without_terms?

    hidden = hidden_author_filters
    load_posts(matching_object_ids(terms: terms, filters: [filters[0] + hidden[0], filters[1] + hidden[1]],
                                   scope: search_scope, id_range: time_id_range, author: positive_search_author))
  end

  def user_posts_search(target_actor_id)
    return [] if query.blank?

    object_ids = matching_object_ids
    return [] if object_ids.empty?

    ActivityPubObject.where(id: object_ids)
                     .where(actor_id: target_actor_id)
                     .where(object_type: 'Note')
                     .where(visibility: %w[public unlisted])
                     .includes(ActivityPubObject::STATUS_INCLUDES)
                     .order('objects.id DESC')
  end

  private

  # since・until の時刻を、投稿のidの範囲にする
  def time_id_range
    [since_time.presence && time_to_snowflake_id(since_time), until_time.presence && time_to_snowflake_id(until_time)]
  end

  def load_posts(object_ids)
    return [] if object_ids.empty?

    ActivityPubObject.where(id: object_ids)
                     .includes(ActivityPubObject::STATUS_INCLUDES)
                     .order('objects.id DESC')
  end

  # 検索語を空白(全角スペースを含む)で区切り、すべての語を含む投稿のidを新しい順に1ページ分返す。
  # このサーバの公開の投稿は、3文字以上の語を trigram の全文検索索引で探し、3文字未満の語は索引に載らないので、
  # 本文の部分一致(LIKE)を同じSQLの条件に足す。3文字以上の語が無ければ、部分一致だけで探す。
  # scope が :all・:library なら、検索する人が関わった投稿(SearchLibrary)も合わせる。
  # filters は、検索の演算子(SearchOperators)が足す投稿(o)・作者(a)の条件と値の組、author は否定でない from: のアカウント
  def matching_object_ids(terms: search_terms, filters: NO_FILTERS, scope: :public, id_range: NO_ID_RANGE, author: nil)
    library = scope != :public && current_user ? library_sources(terms, id_range, filters, author, page_depth) : []
    if scope == :library || (library.any? && library_covers?(author))
      return library.empty? ? [] : execute_id_query(page_sql(library))
    end

    if terms.any? { |term| term.length >= TRIGRAM_MIN_LENGTH } && fts5_table?
      begin
        return execute_id_query(page_sql([fts_source(terms, id_range, filters), *library]))
      rescue ActiveRecord::StatementInvalid, SQLite3::SQLException => e
        Rails.logger.warn "FTS5 search failed: #{e.message}"
      end
    end

    execute_id_query(page_sql([like_source(terms, id_range, filters), *library]))
  rescue ActiveRecord::StatementInvalid, SQLite3::SQLException => e
    Rails.logger.warn "Like search failed: #{e.message}"
    []
  end

  # from: の作者の投稿が、関わった投稿の側だけで足りるか。自分の投稿は公開のものも関わった投稿に入り、
  # 他サーバの人の投稿はこのサーバの公開の投稿に無い
  def library_covers?(author)
    author.present? && (author == current_user || !author.local?)
  end

  def search_terms
    query.to_s.split(/[[:space:]]+/).compact_blank.uniq
  end

  def execute_id_query(sql_with_binds)
    ActiveRecord::Base.connection.execute(ActiveRecord::Base.sanitize_sql(sql_with_binds)).pluck('object_id')
  end

  # 投稿のidを新しい順に返すSQLと値の組(source)を UNION でまとめ、新しい順に1ページ分にする
  def page_sql(sources)
    sql = "#{sources.map(&:first).join(' UNION ')} ORDER BY object_id DESC LIMIT ? OFFSET ?"
    [sql, *sources.flat_map(&:last), limit, offset]
  end

  # 1ページ分を決めるのに、それぞれの source から要る件数(このページまでの件数)
  def page_depth
    limit.to_i + offset.to_i
  end

  # sql の結果を order の新しい順に depth 件までにした source。どの source も先頭から読めば足りるので、
  # 合う投稿が多いときは早く止まる
  def limited_source(sql, binds, order, depth)
    ["SELECT object_id FROM (#{sql} ORDER BY #{order} DESC LIMIT ?)", binds + [depth]]
  end

  # このサーバの公開の投稿を、全文検索の索引で探す
  def fts_source(terms, id_range, filters)
    indexed, short = terms.partition { |term| term.length >= TRIGRAM_MIN_LENGTH }
    conditions = ['fts.content_plaintext MATCH ?', 'a.local = 1']
    binds = [fts_match_expression(indexed)]
    add_like_conditions(conditions, binds, short, 'lps.content_plaintext')
    add_id_range(conditions, binds, id_range, 'lps.object_id')
    conditions.concat(filters[0])
    binds.concat(filters[1])

    sql = <<~SQL.squish
      SELECT lps.object_id AS object_id
      FROM post_search_fts fts
      INNER JOIN post_search lps ON lps.rowid = fts.rowid
      INNER JOIN objects o ON lps.object_id = o.id
      INNER JOIN actors a ON o.actor_id = a.id
      WHERE #{conditions.join(' AND ')}
    SQL
    limited_source(sql, binds, 'lps.object_id', page_depth)
  end

  # このサーバの公開の投稿を、本文の部分一致だけで探す
  def like_source(terms, id_range, filters)
    conditions = ['a.local = 1']
    binds = []
    add_like_conditions(conditions, binds, terms, 'lps.content_plaintext')
    add_id_range(conditions, binds, id_range, 'lps.object_id')
    conditions.concat(filters[0])
    binds.concat(filters[1])

    sql = <<~SQL.squish
      SELECT lps.object_id AS object_id
      FROM post_search lps
      INNER JOIN objects o ON lps.object_id = o.id
      INNER JOIN actors a ON o.actor_id = a.id
      WHERE #{conditions.join(' AND ')}
    SQL
    limited_source(sql, binds, 'lps.object_id', page_depth)
  end

  def add_like_conditions(conditions, binds, terms, column)
    terms.each do |term|
      conditions << "#{column} LIKE ? ESCAPE '\\'"
      binds << "%#{ActiveRecord::Base.sanitize_sql_like(term)}%"
    end
  end

  def add_id_range(conditions, binds, id_range, column)
    since_id, until_id = id_range
    if since_id
      conditions << "#{column} >= ?"
      binds << since_id
    end
    return unless until_id

    conditions << "#{column} <= ?"
    binds << until_id
  end

  # trigramトークナイザ向けのFTS5の検索式。
  # 各語を引用符で囲んだフレーズ(=連続した部分文字列)にしてANDでつなぐ。
  # 引用符の中では「.」「-」「:」やAND・ORなどもただの文字として扱われる。
  # trigramは言語を問わず3文字単位で索引するので、日本語の連続した文字列の途中でも一致する
  # (例:「クラッチバッグ」の中の「バッグ」)
  def fts_match_expression(terms)
    terms.map { |term| "\"#{term.gsub('"', '""')}\"" }.join(' AND ')
  end

  def fts5_table?
    result = ActiveRecord::Base.connection.execute(
      "SELECT name FROM sqlite_master WHERE type='table' AND name='post_search_fts'"
    )
    result.any?
  rescue StandardError
    false
  end

  def time_to_snowflake_id(time)
    Letter::Snowflake.generate_at(time, sequence: 0)
  end
end
