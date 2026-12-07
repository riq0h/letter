# frozen_string_literal: true

# アバターとヘッダーの説明(代替テキスト。Mastodonの accounts.avatar_description・header_description と同じ)。
# 説明の無いアカウントは空文字で持つ。
# down は remove_column を使わない。SQLite の Rails は remove_column で actors を写して入れ替え、
# アカウント検索のトリガー(actors_search_*)が消えるため、ALTER TABLE ... DROP COLUMN で列だけを落とす
class AddImageDescriptionsToActors < ActiveRecord::Migration[8.0]
  COLUMNS = %i[avatar_description header_description].freeze

  def up
    return unless table_exists?(:actors)

    COLUMNS.each do |column|
      add_column :actors, column, :string, default: '', null: false unless column_exists?(:actors, column)
    end
  end

  def down
    return unless table_exists?(:actors)

    COLUMNS.each do |column|
      execute "ALTER TABLE actors DROP COLUMN #{column}" if column_exists?(:actors, column)
    end
  end
end
