# frozen_string_literal: true

# 投稿を1件消す・書き換えるたびに、トリガ(objects_search_delete / objects_search_update)が
# post_search から object_id の行を消す。索引が無いと、そのたびに post_search を全件読む
class AddObjectIdIndexToPostSearch < ActiveRecord::Migration[8.0]
  INDEX_NAME = 'index_post_search_on_object_id'

  def up
    return unless table_exists?(:post_search)

    add_index :post_search, :object_id, name: INDEX_NAME unless index_name_exists?(:post_search, INDEX_NAME)
  end

  def down
    return unless table_exists?(:post_search)

    remove_index :post_search, name: INDEX_NAME if index_name_exists?(:post_search, INDEX_NAME)
  end
end
