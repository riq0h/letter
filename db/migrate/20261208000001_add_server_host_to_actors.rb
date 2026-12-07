# frozen_string_literal: true

# 他サーバのアカウントの id(ap_id)のホスト。ハンドルのドメイン(domain)と違うアカウントだけに入れる
# (ハンドルは user@example.com で、サーバは social.example.com にあるアカウントや、ハンドルを失ったアカウント)。
# NULLは、ハンドルのドメインがそのままサーバのホストであることを表す。既にある記録は、ハンドルのドメインを
# id のホストから決めてあるので、NULLのままでよい。
# ドメインブロックのように、サーバを単位にする扱いで、ハンドルのドメインと合わせて確かめるのに使う
class AddServerHostToActors < ActiveRecord::Migration[8.0]
  INDEX = 'index_actors_on_server_host'

  def up
    return unless table_exists?(:actors)

    add_column :actors, :server_host, :string unless column_exists?(:actors, :server_host)
    return if index_exists?(:actors, :server_host, name: INDEX)

    add_index :actors, :server_host, name: INDEX, where: 'server_host IS NOT NULL'
  end

  # 列は ALTER TABLE ... DROP COLUMN で消す(SQLite 3.35 以上)。remove_column は表を写して作り直すので、
  # actors に付いたアカウント検索のトリガー(20261207000002_create_actor_search.rb)が消えてしまう
  def down
    return unless table_exists?(:actors)

    remove_index :actors, name: INDEX if index_exists?(:actors, :server_host, name: INDEX)
    execute 'ALTER TABLE actors DROP COLUMN server_host' if column_exists?(:actors, :server_host)
  end
end
