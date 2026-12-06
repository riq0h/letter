# frozen_string_literal: true

module HashtagHistoryBuilder
  # 今日から7日分の、タグの日ごとの利用(Mastodonの Tag#history と同じ形)。
  # 一覧では preload_hashtag_histories で、載せるタグの分をまとめて読んでおく
  def build_hashtag_history(hashtag)
    histories = @hashtag_histories&.fetch(hashtag.id, nil) ||
                hashtag.usage_histories.where(date: hashtag_history_dates).to_a
    by_date = histories.index_by(&:date)

    (0..6).map do |i|
      date = i.days.ago.to_date
      record = by_date[date]
      {
        day: date.to_time.to_i.to_s,
        uses: (record&.uses || 0).to_s,
        accounts: (record&.accounts || 0).to_s
      }
    end
  end

  # 一覧に載せるタグの利用を、1回の問い合わせで読む
  def preload_hashtag_histories(tags)
    ids = tags.map(&:id)
    found = TagUsageHistory.where(tag_id: ids, date: hashtag_history_dates).group_by(&:tag_id)
    @hashtag_histories = ids.index_with { |id| found.fetch(id, []) }
  end

  private

  def hashtag_history_dates
    7.days.ago.to_date..Date.current
  end
end
