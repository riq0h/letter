# frozen_string_literal: true

# その日にタグを使ったアカウントを数える問い合わせ(TagUsageHistory.record_usage)が、タグのすべての行ではなく
# その日の行だけを読むための索引。先頭の列が同じ (tag_id) だけの索引は、この索引で足りるので外す
class AddTagCreatedAtIndexToObjectTags < ActiveRecord::Migration[8.0]
  INDEX_NAME = 'index_object_tags_on_tag_id_and_created_at'
  SINGLE_INDEX_NAME = 'index_object_tags_on_tag_id'

  def up
    return unless table_exists?(:object_tags)

    add_index :object_tags, %i[tag_id created_at], name: INDEX_NAME unless index_name_exists?(:object_tags, INDEX_NAME)
    remove_index :object_tags, name: SINGLE_INDEX_NAME if index_name_exists?(:object_tags, SINGLE_INDEX_NAME)
  end

  def down
    return unless table_exists?(:object_tags)

    add_index :object_tags, :tag_id, name: SINGLE_INDEX_NAME unless index_name_exists?(:object_tags, SINGLE_INDEX_NAME)
    remove_index :object_tags, name: INDEX_NAME if index_name_exists?(:object_tags, INDEX_NAME)
  end
end
