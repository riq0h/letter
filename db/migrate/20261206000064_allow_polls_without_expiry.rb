# frozen_string_literal: true

# 締切のない投票(他サーバの Question に endTime も closed も無いもの)を、expires_at が NULL の投票として
# 保存できるようにする(Mastodonの polls.expires_at と同じ)
class AllowPollsWithoutExpiry < ActiveRecord::Migration[8.0]
  def up
    return unless table_exists?(:polls)
    return unless column_exists?(:polls, :expires_at)

    change_column_null :polls, :expires_at, true
  end

  def down
    return unless table_exists?(:polls)
    return unless column_exists?(:polls, :expires_at)

    # NOT NULL に戻す前に、締切のない投票には作成の1日後を入れる
    execute "UPDATE polls SET expires_at = datetime(created_at, '+1 day') WHERE expires_at IS NULL"
    change_column_null :polls, :expires_at, false
  end
end
