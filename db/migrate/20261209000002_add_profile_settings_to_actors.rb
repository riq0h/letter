# frozen_string_literal: true

# プロフィールまわりの列(Mastodonの accounts と同じ意味)。
# moved_to_actor_id: 他サーバのアカウントの引っ越し先(確かめた Move か movedTo から記録する)。外部キーの制約は
#   付けない(SQLite の Rails は制約を足すときに actors を写して入れ替え、アカウント検索のトリガーが消える)。
# also_known_as: このサーバのアカウントの別名(前のアカウントの URI。JSON の配列)。
# attribution_domains: このサーバのアカウントを記事の作者として載せてよいサイトのドメイン(JSON の配列)。
# show_media・show_media_replies・show_featured: プロフィールのタブの設定(既定は出す)。
# down は remove_column を使わない。remove_column は actors を写して入れ替えるので、ALTER TABLE ... DROP COLUMN で列だけを落とす
class AddProfileSettingsToActors < ActiveRecord::Migration[8.0]
  INDEX = 'index_actors_on_moved_to_actor_id'
  LIST_COLUMNS = %i[also_known_as attribution_domains].freeze
  TAB_COLUMNS = %i[show_media show_media_replies show_featured].freeze

  def up
    return unless table_exists?(:actors)

    add_column :actors, :moved_to_actor_id, :integer unless column_exists?(:actors, :moved_to_actor_id)
    unless index_exists?(:actors, :moved_to_actor_id, name: INDEX)
      add_index :actors, :moved_to_actor_id, name: INDEX, where: 'moved_to_actor_id IS NOT NULL'
    end
    LIST_COLUMNS.each do |column|
      add_column :actors, column, :text, default: '[]', null: false unless column_exists?(:actors, column)
    end
    TAB_COLUMNS.each do |column|
      add_column :actors, column, :boolean, default: true, null: false unless column_exists?(:actors, column)
    end
  end

  def down
    return unless table_exists?(:actors)

    remove_index :actors, name: INDEX if index_exists?(:actors, :moved_to_actor_id, name: INDEX)
    (%i[moved_to_actor_id] + LIST_COLUMNS + TAB_COLUMNS).each do |column|
      execute "ALTER TABLE actors DROP COLUMN #{column}" if column_exists?(:actors, column)
    end
  end
end
