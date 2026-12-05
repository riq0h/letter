# frozen_string_literal: true

# 投稿に今載っている添付のidを、載せる順に持つ(Mastodonのstatuses.ordered_media_attachment_idsと同じ)。
# 編集で外した添付は投稿に付けたまま残して編集履歴から引き、この列には載せない。
# 未設定(NULL)の投稿は、付いている添付すべてをidの順に載せる
class AddOrderedMediaAttachmentIdsToObjects < ActiveRecord::Migration[8.0]
  def up
    return unless table_exists?(:objects)
    return if column_exists?(:objects, :ordered_media_attachment_ids)

    add_column :objects, :ordered_media_attachment_ids, :json
  end

  def down
    return unless table_exists?(:objects)
    return unless column_exists?(:objects, :ordered_media_attachment_ids)

    remove_column :objects, :ordered_media_attachment_ids
  end
end
