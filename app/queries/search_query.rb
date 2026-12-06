# frozen_string_literal: true

class SearchQuery
  include SearchOperators

  # trigramの索引に載る語の最短の長さ(これより短い語は MATCH で1件も一致しない)
  TRIGRAM_MIN_LENGTH = 3

  attr_accessor :query, :since_time, :until_time, :limit, :offset, :current_user

  def initialize(attributes = {})
    @query = attributes[:query]
    @since_time = attributes[:since_time]
    @until_time = attributes[:until_time]
    @limit = attributes[:limit] || 30
    @offset = attributes[:offset] || 0
    @current_user = attributes[:current_user]
  end

  def search
    return [] if query.blank?

    # from:me 等の検索演算子を処理
    if search_operators?
      search_with_operators
    elsif since_time.present? || until_time.present?
      search_with_time_range
    else
      search_full_text_only
    end
  end

  def timeline(max_id: nil, min_id: nil)
    base_query = ActivityPubObject.joins(:actor)
                                  .where(object_type: 'Note')
                                  .where(local: true)
                                  .where(visibility: 'public')

    base_query = base_query.where(objects: { id: ...max_id }) if max_id.present?
    base_query = base_query.where('objects.id > ?', min_id) if min_id.present?
    base_query.order('objects.id DESC').limit(limit)
  end

  def user_posts(actor_id, max_id: nil)
    base_query = ActivityPubObject.where(actor_id: actor_id)
                                  .where(object_type: 'Note')
                                  .where(visibility: %w[public unlisted])

    base_query = base_query.where(objects: { id: ...max_id }) if max_id.present?
    base_query.order('objects.id DESC').limit(limit)
  end

  def posts_in_time_range(start_time, end_time)
    start_id = time_to_snowflake_id(start_time)
    end_id = time_to_snowflake_id(end_time)

    ActivityPubObject.where('objects.id BETWEEN ? AND ?', start_id, end_id)
                     .where(object_type: 'Note')
                     .where(local: true)
                     .order('objects.id DESC')
                     .limit(limit)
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

  def search_with_time_range
    since_id = since_time.present? ? time_to_snowflake_id(since_time) : nil
    until_id = until_time.present? ? time_to_snowflake_id(until_time) : nil

    load_posts(matching_object_ids(since_id: since_id, until_id: until_id))
  end

  def search_full_text_only
    load_posts(matching_object_ids)
  end

  def load_posts(object_ids)
    return [] if object_ids.empty?

    ActivityPubObject.where(id: object_ids)
                     .includes(ActivityPubObject::STATUS_INCLUDES)
                     .order('objects.id DESC')
  end

  # 検索語を空白(全角スペースを含む)で区切り、すべての語を含む投稿のidを新しい順に返す。
  # 3文字以上の語は trigram の全文検索索引で探し、3文字未満の語は索引に載らないので、
  # 本文の部分一致(LIKE)を同じSQLの条件に足す。3文字以上の語が無ければ、部分一致だけで探す。
  # filters は、検索の演算子(SearchOperators)が足す投稿(o)の条件と値の組
  def matching_object_ids(since_id: nil, until_id: nil, terms: search_terms, filters: [[], []])
    return [] if terms.empty?

    indexed, short = terms.partition { |term| term.length >= TRIGRAM_MIN_LENGTH }
    if indexed.any? && fts5_table?
      begin
        return execute_id_query(fts_sql(indexed, short, since_id, until_id, filters))
      rescue ActiveRecord::StatementInvalid, SQLite3::SQLException => e
        Rails.logger.warn "FTS5 search failed: #{e.message}"
      end
    end

    execute_id_query(like_sql(terms, since_id, until_id, filters))
  rescue ActiveRecord::StatementInvalid, SQLite3::SQLException => e
    Rails.logger.warn "Like search failed: #{e.message}"
    []
  end

  def search_terms
    query.to_s.split(/[[:space:]]+/).compact_blank.uniq
  end

  def execute_id_query(sql_with_binds)
    ActiveRecord::Base.connection.execute(ActiveRecord::Base.sanitize_sql(sql_with_binds)).pluck('object_id')
  end

  def fts_sql(indexed, short, since_id, until_id, filters)
    conditions = ['fts.content_plaintext MATCH ?']
    binds = [fts_match_expression(indexed)]
    add_like_conditions(conditions, binds, short)
    add_id_range(conditions, binds, since_id, until_id)
    conditions.concat(filters[0])
    binds.concat(filters[1])

    sql = <<~SQL.squish
      SELECT lps.object_id
      FROM post_search_fts fts
      INNER JOIN post_search lps ON lps.rowid = fts.rowid
      INNER JOIN objects o ON lps.object_id = o.id
      INNER JOIN actors a ON o.actor_id = a.id
      WHERE #{conditions.join(' AND ')}
        AND a.local = 1
      ORDER BY lps.object_id DESC
      LIMIT ? OFFSET ?
    SQL
    [sql, *binds, limit, offset]
  end

  def like_sql(terms, since_id, until_id, filters)
    conditions = []
    binds = []
    add_like_conditions(conditions, binds, terms)
    add_id_range(conditions, binds, since_id, until_id)
    conditions.concat(filters[0])
    binds.concat(filters[1])

    sql = <<~SQL.squish
      SELECT lps.object_id
      FROM post_search lps
      INNER JOIN objects o ON lps.object_id = o.id
      INNER JOIN actors a ON o.actor_id = a.id
      WHERE #{conditions.join(' AND ')}
        AND a.local = 1
      ORDER BY lps.object_id DESC
      LIMIT ? OFFSET ?
    SQL
    [sql, *binds, limit, offset]
  end

  def add_like_conditions(conditions, binds, terms)
    terms.each do |term|
      conditions << "lps.content_plaintext LIKE ? ESCAPE '\\'"
      binds << "%#{ActiveRecord::Base.sanitize_sql_like(term)}%"
    end
  end

  def add_id_range(conditions, binds, since_id, until_id)
    if since_id
      conditions << 'lps.object_id >= ?'
      binds << since_id
    end
    return unless until_id

    conditions << 'lps.object_id <= ?'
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

  def snowflake_id_to_time(snowflake_id)
    Letter::Snowflake.extract_timestamp(snowflake_id)
  rescue StandardError
    nil
  end
end
