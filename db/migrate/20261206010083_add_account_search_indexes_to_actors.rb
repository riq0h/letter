# frozen_string_literal: true

# アカウント検索(AccountSearchService)の前方一致で使う索引。
# 大文字小文字を区別しない比較を lower() の式で行うので、同じ式の索引を持つ
class AddAccountSearchIndexesToActors < ActiveRecord::Migration[8.0]
  INDEXES = {
    'index_actors_on_lower_username' => 'lower(username)',
    'index_actors_on_lower_display_name' => 'lower(display_name)'
  }.freeze

  def up
    return unless table_exists?(:actors)

    INDEXES.each do |name, expression|
      add_index :actors, expression, name: name unless index_name_exists?(:actors, name)
    end
  end

  def down
    return unless table_exists?(:actors)

    INDEXES.each_key do |name|
      remove_index :actors, name: name if index_name_exists?(:actors, name)
    end
  end
end
