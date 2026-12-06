# frozen_string_literal: true

# 利用者のフィルタを、返す投稿に当てる
module StatusFiltering
  extend ActiveSupport::Concern

  private

  # フィルタは最初に使うときに1回だけ読む
  def status_filter_matcher
    @status_filter_matcher ||= StatusFilterMatcher.for(current_user)
  end

  # Statusのfiltered(MastodonのFilterResultの配列)
  def serialized_filter_results(status)
    status_filter_matcher.results_for(status).map do |result|
      {
        filter: serialized_matched_filter(result.filter),
        keyword_matches: result.keyword_matches,
        status_matches: result.status_matches
      }
    end
  end

  # FilterResultの中のフィルタには、キーワードと対象の投稿を入れない(Mastodonと同じ)
  def serialized_matched_filter(filter)
    {
      id: filter.id.to_s,
      title: filter.title,
      context: filter.context,
      expires_at: filter.expires_at&.iso8601,
      filter_action: filter.filter_action
    }
  end

  # hideのフィルタに一致した投稿とそのブーストを、その文脈の一覧から外す
  def reject_hidden_statuses(items, context)
    return items if status_filter_matcher.empty?

    items.reject { |item| status_filter_matcher.hidden?(item.is_a?(Reblog) ? item.object : item, context) }
  end
end
