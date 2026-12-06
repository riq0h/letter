# frozen_string_literal: true

# 他サーバの投票を最後に受け取った・取得した時刻(Mastodonの polls.last_fetched_at と同じ)。
# 表示したときに取り直すかを決めるのに使う(Poll#possibly_stale?)。NULLは記録が無いことを表す
class AddLastFetchedAtToPolls < ActiveRecord::Migration[8.0]
  def up
    return unless table_exists?(:polls)
    return if column_exists?(:polls, :last_fetched_at)

    add_column :polls, :last_fetched_at, :datetime
  end

  def down
    return unless table_exists?(:polls)
    return unless column_exists?(:polls, :last_fetched_at)

    remove_column :polls, :last_fetched_at
  end
end
