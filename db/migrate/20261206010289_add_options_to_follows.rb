# frozen_string_literal: true

# フォローごとの設定(Mastodonの follows.show_reblogs / notify / languages と同じ)。
# show_reblogs: 相手のブーストをホームに出すか。notify: 相手の新しい投稿を通知するか。
# languages: ホームに出す投稿の言語(NULLはすべて)
class AddOptionsToFollows < ActiveRecord::Migration[8.0]
  def up
    return unless table_exists?(:follows)

    add_column :follows, :show_reblogs, :boolean, default: true, null: false unless column_exists?(:follows, :show_reblogs)
    add_column :follows, :notify, :boolean, default: false, null: false unless column_exists?(:follows, :notify)
    add_column :follows, :languages, :json unless column_exists?(:follows, :languages)
  end

  def down
    return unless table_exists?(:follows)

    remove_column :follows, :languages if column_exists?(:follows, :languages)
    remove_column :follows, :notify if column_exists?(:follows, :notify)
    remove_column :follows, :show_reblogs if column_exists?(:follows, :show_reblogs)
  end
end
