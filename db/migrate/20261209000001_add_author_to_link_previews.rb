# frozen_string_literal: true

# リンクプレビューの作者の名前とURL(ページのJSON-LDの author か og:author から取る)。
# APIのカードの author_name・author_url に出す。今あるプレビューは、次に取り直すときに入る
class AddAuthorToLinkPreviews < ActiveRecord::Migration[8.0]
  def up
    return unless table_exists?(:link_previews)

    add_column :link_previews, :author_name, :string unless column_exists?(:link_previews, :author_name)
    add_column :link_previews, :author_url, :string unless column_exists?(:link_previews, :author_url)
  end

  def down
    return unless table_exists?(:link_previews)

    remove_column :link_previews, :author_url if column_exists?(:link_previews, :author_url)
    remove_column :link_previews, :author_name if column_exists?(:link_previews, :author_name)
  end
end
