# frozen_string_literal: true

# 公開の投稿を他サーバの全文検索に載せてよいか(Mastodonの accounts.indexable と同じ)。
# 見つけやすさ(discoverable)とは別の設定で、既定は載せない
class AddIndexableToActors < ActiveRecord::Migration[8.0]
  def up
    return unless table_exists?(:actors)
    return if column_exists?(:actors, :indexable)

    add_column :actors, :indexable, :boolean, default: false, null: false
  end

  def down
    return unless table_exists?(:actors)
    return unless column_exists?(:actors, :indexable)

    remove_column :actors, :indexable
  end
end
