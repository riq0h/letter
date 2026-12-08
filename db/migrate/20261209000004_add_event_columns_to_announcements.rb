# frozen_string_literal: true

# お知らせ(announcements)に、もとになったサーバの出来事の見分け(event_key)と、1件にまとめた出来事の対象
# (event_domains。その日に配送を止めたサーバのドメイン)を足す。お知らせは、配送を止めたサーバやリレーの
# 購読の失敗など、所有者が知っておくべきサーバの出来事から作る。同じ出来事を重ねて出さないよう、event_key に
# 一意の索引を付ける(人が書いたお知らせのように出来事の無いものは NULL)。
# マイグレーションは3つのデータベースすべてで走るので、announcements の無いデータベースでは何もしない
class AddEventColumnsToAnnouncements < ActiveRecord::Migration[8.0]
  def up
    return unless table_exists?(:announcements)

    add_column :announcements, :event_key, :string unless column_exists?(:announcements, :event_key)
    add_column :announcements, :event_domains, :json unless column_exists?(:announcements, :event_domains)
    add_index :announcements, :event_key, unique: true, if_not_exists: true
  end

  def down
    return unless table_exists?(:announcements)

    remove_index :announcements, :event_key, if_exists: true
    remove_column :announcements, :event_domains if column_exists?(:announcements, :event_domains)
    remove_column :announcements, :event_key if column_exists?(:announcements, :event_key)
  end
end
