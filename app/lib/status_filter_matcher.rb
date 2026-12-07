# frozen_string_literal: true

# 利用者のフィルタ(期限内のもの)を投稿に当てる。キーワードはフィルタごとに1つの正規表現にまとめておき、
# 投稿ごとの結果も覚えるので、リクエストごとに1つ作って使い回す
# (MastodonのCustomFilter.cached_filters_forとapply_cached_filtersに当たる)
class StatusFilterMatcher
  Rule = Data.define(:filter, :keywords, :status_ids)
  # MastodonのFilterResult。一致が無い側はnil
  Result = Data.define(:filter, :keyword_matches, :status_matches)

  def self.for(actor)
    return new(nil, []) unless actor

    new(actor.id, actor.filters.active.includes(:filter_keywords, :filter_statuses).to_a)
  end

  def initialize(actor_id, filters)
    @actor_id = actor_id
    @rules = filters.filter_map { |filter| build_rule(filter) }
    @results = {}
  end

  delegate :empty?, to: :@rules

  # 投稿に一致したフィルタ。文脈や動作(warn・blur・hide)では絞らない。どこでどう見せるかは、
  # 受け取ったクライアントがフィルタの文脈を見て決める(Mastodonと同じ)
  def results_for(status)
    return [] if @rules.empty? || status.nil?

    @results[status.id] ||= begin
      text = keyword_rules? ? searchable_text(status) : ''
      @rules.filter_map { |rule| apply_rule(rule, status, text) }
    end
  end

  # その文脈の一覧から外す投稿か。hideのフィルタが、その文脈で一致したもの。自分の投稿は外さない
  # (Mastodonのウェブ画面のmakeGetStatusが、受け取った投稿を表示から外す条件と同じ)
  def hidden?(status, context)
    return false if status.nil? || status.actor_id == @actor_id

    results_for(status).any? do |result|
      result.filter.filter_action == 'hide' && result.filter.context.include?(context)
    end
  end

  private

  def build_rule(filter)
    patterns = filter.filter_keywords.filter_map { |keyword| keyword_pattern(keyword) }
    status_ids = filter.filter_statuses.to_set { |filter_status| filter_status.status_id.to_s }
    return if patterns.empty? && status_ids.empty?

    Rule.new(filter, (Regexp.union(patterns) if patterns.any?), status_ids)
  end

  # 大文字と小文字は区別しない。whole_wordなら、キーワードの端が単語の文字のときだけ、その端を
  # 単語の境界に合わせる(MastodonのCustomFilterKeyword#to_regexと同じ)
  def keyword_pattern(filter_keyword)
    keyword = filter_keyword.keyword.to_s
    return if keyword.empty?

    escaped = Regexp.escape(keyword)
    return /#{escaped}/i unless filter_keyword.whole_word?

    leading = keyword.match?(/\A[[:word:]]/) ? '\b' : ''
    trailing = keyword.match?(/[[:word:]]\z/) ? '\b' : ''
    /#{leading}#{escaped}#{trailing}/i
  end

  def keyword_rules?
    @rules.any?(&:keywords)
  end

  def apply_rule(rule, status, text)
    match = rule.keywords&.match(text)
    keyword_matches = [match.to_s] if match
    status_matches = [status.id.to_s] if rule.status_ids.include?(status.id.to_s)
    return unless keyword_matches || status_matches

    Result.new(rule.filter, keyword_matches, status_matches)
  end

  # キーワードを探す文章。注意書き、本文、投票の選択肢、メディアの説明
  # (MastodonのStatus#searchable_textと同じ)
  def searchable_text(status)
    [
      status.summary,
      plain_text(status.content),
      status.poll&.option_titles&.join("\n\n"),
      status.media_attachments.filter_map(&:description).join("\n\n")
    ].compact.join("\n\n")
  end

  # HTMLの本文を文字だけにする。改行と段落の切れ目は改行にして、前後の語がつながらないようにする
  def plain_text(content)
    return '' if content.blank?
    return content unless content.match?(/[<&]/)

    fragment = Nokogiri::HTML5.fragment(content)
    fragment.css('br').each { |node| node.replace("\n") }
    fragment.css('p').each { |node| node.add_next_sibling("\n\n") }
    fragment.text
  rescue ArgumentError
    content
  end
end
