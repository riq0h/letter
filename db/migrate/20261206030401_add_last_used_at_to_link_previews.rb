# frozen_string_literal: true

# リンクプレビューを最後に表示に使った時刻。updated_at(最後に取りに行った時刻)とは別に持つ。
# NULLは記録が無いことを表し、保持期間の掃除は updated_at だけで判断する
class AddLastUsedAtToLinkPreviews < ActiveRecord::Migration[8.0]
  def up
    return unless table_exists?(:link_previews)
    return if column_exists?(:link_previews, :last_used_at)

    add_column :link_previews, :last_used_at, :datetime
  end

  def down
    return unless table_exists?(:link_previews)
    return unless column_exists?(:link_previews, :last_used_at)

    remove_column :link_previews, :last_used_at
  end
end
