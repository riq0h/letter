# frozen_string_literal: true

# リレーの向き(direction)。bidirectional(双方向)は公開投稿を送り、リレーが中継した投稿も受け取る。
# broadcast(送るだけ)は公開投稿を送るが、リレーが中継した投稿は受け取らない
# (Mastodonの Relay#direction と同じ分け方)。すでにあるリレーは双方向になる。
# マイグレーションは3つのデータベースすべてで走るので、relays の無いデータベースでは何もしない
class AddDirectionToRelays < ActiveRecord::Migration[8.0]
  def up
    return unless table_exists?(:relays)
    return if column_exists?(:relays, :direction)

    add_column :relays, :direction, :string, null: false, default: 'bidirectional'
  end

  def down
    return unless table_exists?(:relays)

    remove_column :relays, :direction if column_exists?(:relays, :direction)
  end
end
