# frozen_string_literal: true

# リンクプレビューの作者のアカウント(Mastodonの preview_cards の author_account_id・unverified_author_account_id)。
# author_actor_id: ページの fediverse:creator が名乗るアカウントで、そのアカウントの attribution_domains に
#   ページのドメイン(か親のドメイン)があるもの。APIのカードの authors に出す。
# unverified_author_actor_id: 名乗られたのがこのサーバのアカウントで、ドメインが無いもの。本人にだけ
#   missing_attribution を出す。
# 外部キーの制約は付けない(アカウントを消したときは Actor の dependent: :nullify で空にする)。
# 今あるプレビューは、次に取り直すときに入る
class AddAuthorActorsToLinkPreviews < ActiveRecord::Migration[8.0]
  COLUMNS = {
    author_actor_id: 'index_link_previews_on_author_actor_id',
    unverified_author_actor_id: 'index_link_previews_on_unverified_author_actor_id'
  }.freeze

  def up
    return unless table_exists?(:link_previews)

    COLUMNS.each do |column, index|
      add_column :link_previews, column, :integer unless column_exists?(:link_previews, column)
      add_index :link_previews, column, name: index, where: "#{column} IS NOT NULL" unless index_exists?(:link_previews, column, name: index)
    end
  end

  def down
    return unless table_exists?(:link_previews)

    COLUMNS.each do |column, index|
      remove_index :link_previews, name: index if index_exists?(:link_previews, column, name: index)
      remove_column :link_previews, column if column_exists?(:link_previews, column)
    end
  end
end
