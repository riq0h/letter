# frozen_string_literal: true

# タグの投稿をIDの新しい順に1ページぶんだけ読む(公開のタグページ、APIのタグのタイムライン)ための索引。
# 索引の順に読めば並べ替えが要らず、ページの件数で読み終わる
class AddTagObjectIndexToObjectTags < ActiveRecord::Migration[8.0]
  INDEX_NAME = 'index_object_tags_on_tag_id_and_object_id'

  def up
    return unless table_exists?(:object_tags)
    return if index_name_exists?(:object_tags, INDEX_NAME)

    add_index :object_tags, %i[tag_id object_id], name: INDEX_NAME
  end

  def down
    return unless table_exists?(:object_tags)
    return unless index_name_exists?(:object_tags, INDEX_NAME)

    remove_index :object_tags, name: INDEX_NAME
  end
end
