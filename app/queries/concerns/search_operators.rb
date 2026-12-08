# frozen_string_literal: true

# 投稿の検索の演算子。書き方と意味はMastodonの SearchQueryTransformer と同じにし、このサーバの投稿の検索で
# 扱えるものを扱う:
# - from:me・from:ユーザ名・from:ユーザ名@ドメイン。他サーバの人の投稿は、自分が関わった投稿の中から探す
# - has:・is: media・image・video・audio・poll・sensitive・reply・quote
# - before:・after:・during: 日付(このサーバの時刻帯の日付。after: はその日の翌日から)
# - language: 言語
# - in:library(自分が関わった投稿だけ)・in:public(このサーバの公開の投稿だけ)。無ければ両方から探す
# 先頭に - を付けると、その条件に合わない投稿にする。ほかの「名前:値」は、ふつうの検索語として扱う。
# 検索語が無いときは、in:library か from:me のときだけ探す(Mastodonと同じ。Mastodonと違い、エラーにはせず空の結果にする)
module SearchOperators
  SUPPORTED_PREFIXES = %w[from has is before after during language in].freeze
  CLAUSE_RE = /\A(-)?([a-z]+):(\S+)\z/i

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

  # 演算子を除いた検索語
  def plain_search_terms
    search_terms.reject { |token| operator_clause(token) }
  end

  # 探す範囲。in: が複数あれば最後のものが効く(Mastodonと同じ)。
  # :library は自分が関わった投稿、:public はこのサーバの公開の投稿、:all はその両方
  def search_scope
    value = search_terms.filter_map do |token|
      _negated, prefix, term = operator_clause(token)
      term if prefix == 'in'
    end.last
    case value&.downcase
    when 'library' then :library
    when 'public' then :public
    else :all
    end
  end

  # 検索語が無くても探すか(Mastodonの SearchQueryTransformer::Query#validate_clauses! と同じ)
  def search_without_terms?
    search_scope == :library || own_posts_search?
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
      next if prefix.nil? || prefix == 'in'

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

  # from: のアカウント。me はログイン中のアカウント。ほかはハンドルで知っているアカウント(他サーバの人も含む)
  def search_author(value)
    return current_user if value.casecmp?('me')

    username, domain = value.delete_prefix('@').split('@', 2)
    Actor.find_handle(username, domain)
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

  # 否定でない from: のアカウント(複数あれば最初のもの。条件はどれも operator_filters で掛かる)
  def positive_search_author
    search_terms.each do |token|
      negated, prefix, value = operator_clause(token)
      next unless prefix == 'from' && !negated

      author = search_author(value)
      return author if author
    end
    nil
  end

  # from:me(自分のハンドルでも)で、自分の投稿を探すか
  def own_posts_search?
    search_terms.any? do |token|
      negated, prefix, value = operator_clause(token)
      prefix == 'from' && !negated && own_posts_value?(value)
    end
  end

  def own_posts_value?(value)
    current_user.present? && search_author(value) == current_user
  end
end
